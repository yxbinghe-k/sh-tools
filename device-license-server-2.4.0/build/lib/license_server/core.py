from __future__ import annotations

import base64
import hashlib
import json
import os
import re
import sqlite3
import tempfile
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, Optional

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey


SERIAL_RE = re.compile(r"^[0-9A-F]{10}$")
FINGERPRINT_RE = re.compile(r"^[0-9a-f]{64}$")


def utc_now() -> str:
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")


def precise_utc_now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="microseconds").replace("+00:00", "Z")


def timestamp_after(left: str, right: str) -> bool:
    return datetime.fromisoformat(left.replace("Z", "+00:00")) > datetime.fromisoformat(right.replace("Z", "+00:00"))


def canonical_json(data: Dict[str, Any]) -> bytes:
    # Stable serialization for records and future protocol signing.
    return json.dumps(data, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")


def ensure_private_dir(path: Path) -> None:
    path.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.chmod(str(path), 0o700)


def atomic_write(path: Path, data: bytes, mode: int = 0o600) -> None:
    ensure_private_dir(path.parent)
    fd, tmp_name = tempfile.mkstemp(prefix="." + path.name + ".", dir=str(path.parent))
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp_name, path)
        os.chmod(str(path), mode)
        dir_fd = os.open(str(path.parent), os.O_RDONLY)
        try:
            os.fsync(dir_fd)
        finally:
            os.close(dir_fd)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


class _ClosingSQLiteConnection(sqlite3.Connection):
    """Keep sqlite's commit/rollback context semantics and close deterministically."""
    def __exit__(self, exc_type, exc_value, traceback):
        try:
            return super().__exit__(exc_type, exc_value, traceback)
        finally:
            self.close()


class LicenseStore:
    def __init__(self, root: Path):
        self.root = root
        self.config_dir = root / "config"
        self.keys_dir = root / "keys"
        self.data_dir = root / "data"
        self.devices_dir = self.data_dir / "devices"
        self.records_dir = root / "records"
        self.audit_dir = root / "logs"
        for p in (root, self.config_dir, self.keys_dir, self.data_dir,
                  self.devices_dir, self.records_dir, self.audit_dir,
                  self.records_dir / "registration"):
            ensure_private_dir(p)
        self.db_path = self.data_dir / "license.sqlite3"
        self._init_db()

    def connect(self):
        con = sqlite3.connect(str(self.db_path), timeout=30, factory=_ClosingSQLiteConnection)
        con.row_factory = sqlite3.Row
        con.execute("PRAGMA foreign_keys=ON")
        con.execute("PRAGMA journal_mode=WAL")
        con.execute("PRAGMA synchronous=FULL")
        return con

    def _init_db(self):
        with self.connect() as con:
            con.executescript("""
            CREATE TABLE IF NOT EXISTS devices (
                serial TEXT PRIMARY KEY,
                fingerprint TEXT NOT NULL,
                public_key_pem TEXT NOT NULL,
                public_key_id TEXT NOT NULL,
                status TEXT NOT NULL CHECK(status IN ('ACTIVE','DISABLED')),
                registered_at TEXT NOT NULL,
                updated_at TEXT NOT NULL,
                metadata_json TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS authorization_revocations (
                serial TEXT PRIMARY KEY,
                fingerprint TEXT NOT NULL,
                revoked_at TEXT NOT NULL,
                actor TEXT NOT NULL,
                reason TEXT NOT NULL,
                ssh_host TEXT NOT NULL,
                remote_archive_path TEXT
            );
            CREATE TABLE IF NOT EXISTS issued_authorizations (
                serial TEXT PRIMARY KEY,
                license_id TEXT NOT NULL UNIQUE,
                fingerprint TEXT NOT NULL,
                payload_json TEXT NOT NULL,
                signature TEXT NOT NULL,
                key_id TEXT NOT NULL,
                issued_at TEXT NOT NULL,
                actor TEXT NOT NULL,
                delivery_status TEXT NOT NULL DEFAULT 'PENDING',
                delivered_at TEXT,
                device_verified_at TEXT,
                device_key_id TEXT
            );
            CREATE TABLE IF NOT EXISTS device_challenges (
                challenge_id TEXT PRIMARY KEY,
                serial TEXT NOT NULL,
                fingerprint TEXT NOT NULL,
                nonce TEXT NOT NULL,
                purpose TEXT NOT NULL,
                challenge_json TEXT NOT NULL,
                created_at TEXT NOT NULL,
                expires_at TEXT NOT NULL,
                used_at TEXT
            );
            CREATE INDEX IF NOT EXISTS idx_device_challenges_serial ON device_challenges(serial,created_at);
            CREATE TABLE IF NOT EXISTS audit (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                event_id TEXT NOT NULL UNIQUE,
                event_type TEXT NOT NULL,
                occurred_at TEXT NOT NULL,
                actor TEXT NOT NULL,
                subject TEXT NOT NULL,
                payload_json TEXT NOT NULL,
                previous_hash TEXT NOT NULL,
                event_hash TEXT NOT NULL UNIQUE
            );
            CREATE INDEX IF NOT EXISTS idx_audit_time ON audit(occurred_at);
            CREATE INDEX IF NOT EXISTS idx_devices_fingerprint ON devices(fingerprint);

            CREATE TABLE IF NOT EXISTS products (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                product_key TEXT NOT NULL UNIQUE,
                manufacturer TEXT NOT NULL,
                product_model TEXT NOT NULL,
                product_series TEXT NOT NULL,
                material_code TEXT NOT NULL,
                created_at TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS production_batches (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                product_id INTEGER NOT NULL REFERENCES products(id),
                production_date TEXT NOT NULL,
                created_at TEXT NOT NULL,
                UNIQUE(product_id, production_date)
            );
            CREATE TABLE IF NOT EXISTS barcode_registry (
                barcode TEXT PRIMARY KEY CHECK(length(barcode)=10 AND barcode NOT GLOB '*[^0-9]*'),
                serial TEXT NOT NULL UNIQUE,
                allocation_source TEXT NOT NULL CHECK(allocation_source IN ('AUTO','CUSTOM')),
                assigned_at TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS ip_registry (
                ip_cidr TEXT PRIMARY KEY,
                serial TEXT NOT NULL,
                hostname TEXT NOT NULL,
                status TEXT NOT NULL CHECK(status IN ('ACTIVE','RETIRED')),
                assigned_at TEXT NOT NULL,
                retired_at TEXT
            );
            CREATE UNIQUE INDEX IF NOT EXISTS idx_ip_registry_active_serial
                ON ip_registry(serial) WHERE status='ACTIVE';
            CREATE TABLE IF NOT EXISTS production_devices (
                serial TEXT PRIMARY KEY,
                fingerprint TEXT NOT NULL,
                hostname TEXT NOT NULL,
                n2n_ip TEXT NOT NULL,
                barcode TEXT NOT NULL UNIQUE REFERENCES barcode_registry(barcode),
                product_id INTEGER REFERENCES products(id),
                batch_id INTEGER REFERENCES production_batches(id),
                identity_status TEXT NOT NULL,
                ssh_host TEXT NOT NULL,
                ssh_user TEXT NOT NULL,
                ssh_port INTEGER NOT NULL,
                ssh_identity_file TEXT,
                registered_at TEXT NOT NULL,
                updated_at TEXT NOT NULL,
                hardware_json TEXT NOT NULL,
                UNIQUE(hostname),
                UNIQUE(n2n_ip)
            );
            CREATE UNIQUE INDEX IF NOT EXISTS idx_production_devices_fingerprint
                ON production_devices(fingerprint);
            CREATE TABLE IF NOT EXISTS barcode_sequence (
                sequence_name TEXT PRIMARY KEY,
                next_value INTEGER NOT NULL CHECK(next_value BETWEEN 1 AND 10000000000)
            );
            INSERT OR IGNORE INTO barcode_sequence(sequence_name,next_value)
                VALUES('default',1);
            CREATE TABLE IF NOT EXISTS countries (
                alpha2 TEXT PRIMARY KEY CHECK(length(alpha2)=2),
                name_en TEXT NOT NULL,
                enabled INTEGER NOT NULL DEFAULT 1 CHECK(enabled IN (0,1))
            );
            """)
            country_file = Path(__file__).with_name("countries.json")
            if country_file.is_file():
                countries = json.loads(country_file.read_text(encoding="utf-8"))
                con.executemany("INSERT OR IGNORE INTO countries(alpha2,name_en) VALUES(?,?)",
                                [(x["code"], x["name_en"]) for x in countries])
            issued_columns = {row["name"] for row in con.execute("PRAGMA table_info(issued_authorizations)").fetchall()}
            if "device_verified_at" not in issued_columns:
                con.execute("ALTER TABLE issued_authorizations ADD COLUMN device_verified_at TEXT")
            if "device_key_id" not in issued_columns:
                con.execute("ALTER TABLE issued_authorizations ADD COLUMN device_key_id TEXT")
            columns = {row["name"] for row in con.execute("PRAGMA table_info(production_devices)").fetchall()}
            if "country_code" not in columns:
                con.execute("ALTER TABLE production_devices ADD COLUMN country_code TEXT REFERENCES countries(alpha2)")
            if "region_code_mode" not in columns:
                con.execute("ALTER TABLE production_devices ADD COLUMN region_code_mode TEXT")
            # Backfill the ISO country code for existing records when the old prefix is valid.
            from .country import validate_hostname, COUNTRY_MAP
            for row in con.execute("SELECT serial,hostname,country_code,region_code_mode FROM production_devices").fetchall():
                try:
                    code, _ = validate_hostname(row["hostname"], allow_custom=True)
                    if row["country_code"] is None:
                        con.execute("UPDATE production_devices SET country_code=? WHERE serial=?", (code, row["serial"]))
                    if row["region_code_mode"] is None:
                        mode = "ISO" if code in COUNTRY_MAP else "CUSTOM"
                        con.execute("UPDATE production_devices SET region_code_mode=? WHERE serial=?", (mode, row["serial"]))
                except ValueError:
                    pass

    def server_key_paths(self):
        return self.keys_dir / "ed25519-private.pem", self.keys_dir / "ed25519-public.pem"

    def server_keygen(self, force: bool = False) -> Dict[str, str]:
        private_path, public_path = self.server_key_paths()
        if (private_path.exists() or public_path.exists()) and not force:
            raise ValueError("服务器密钥已存在；如确需轮换，请使用 --force，并先备份旧密钥")
        if force:
            stamp = utc_now().replace(":", "").replace("-", "")
            if private_path.exists():
                backup = self.keys_dir / ("ed25519-private-" + stamp + ".pem.bak")
                os.replace(private_path, backup)
                os.chmod(str(backup), 0o600)
            if public_path.exists():
                backup = self.keys_dir / ("ed25519-public-" + stamp + ".pem.bak")
                os.replace(public_path, backup)
                os.chmod(str(backup), 0o644)
        private_key = Ed25519PrivateKey.generate()
        public_key = private_key.public_key()
        private_pem = private_key.private_bytes(
            serialization.Encoding.PEM,
            serialization.PrivateFormat.PKCS8,
            serialization.NoEncryption()
        )
        public_pem = public_key.public_bytes(
            serialization.Encoding.PEM,
            serialization.PublicFormat.SubjectPublicKeyInfo
        )
        atomic_write(private_path, private_pem, 0o600)
        atomic_write(public_path, public_pem, 0o644)
        raw_public = public_key.public_bytes(
            serialization.Encoding.Raw,
            serialization.PublicFormat.Raw
        )
        key_id = hashlib.sha256(raw_public).hexdigest()[:16]
        return {"key_id": key_id, "public_key": str(public_path), "private_key": str(private_path)}

    def load_server_private(self) -> Ed25519PrivateKey:
        private_path, _ = self.server_key_paths()
        if not private_path.is_file():
            raise FileNotFoundError("服务器私钥不存在，请先执行 dls server-keygen")
        mode = private_path.stat().st_mode & 0o777
        if mode & 0o077:
            raise PermissionError("服务器私钥权限过宽，要求 0600")
        key = serialization.load_pem_private_key(private_path.read_bytes(), password=None)
        if not isinstance(key, Ed25519PrivateKey):
            raise ValueError("服务器私钥不是 Ed25519")
        return key

    def load_server_public(self) -> Ed25519PublicKey:
        _, public_path = self.server_key_paths()
        if not public_path.is_file():
            raise FileNotFoundError("服务器公钥不存在")
        key = serialization.load_pem_public_key(public_path.read_bytes())
        if not isinstance(key, Ed25519PublicKey):
            raise ValueError("服务器公钥不是 Ed25519")
        return key

    @staticmethod
    def load_device_public_key(path: Path):
        key = serialization.load_pem_public_key(path.read_bytes())
        if not isinstance(key, Ed25519PublicKey):
            raise ValueError("设备公钥必须为 Ed25519 PEM 公钥")
        pem = key.public_bytes(
            serialization.Encoding.PEM,
            serialization.PublicFormat.SubjectPublicKeyInfo
        ).decode("ascii")
        raw = key.public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
        return pem, hashlib.sha256(raw).hexdigest()[:16]

    def _append_audit(self, con, event_type: str, actor: str, subject: str, payload: Dict[str, Any]):
        import uuid
        event_id = str(uuid.uuid4())
        occurred_at = utc_now()
        payload_json = canonical_json(payload).decode("utf-8")
        row = con.execute("SELECT event_hash FROM audit ORDER BY id DESC LIMIT 1").fetchone()
        previous_hash = row["event_hash"] if row else "0" * 64
        material = {
            "event_id": event_id,
            "event_type": event_type,
            "occurred_at": occurred_at,
            "actor": actor,
            "subject": subject,
            "payload": payload,
            "previous_hash": previous_hash
        }
        event_hash = hashlib.sha256(canonical_json(material)).hexdigest()
        con.execute("""
            INSERT INTO audit(event_id,event_type,occurred_at,actor,subject,payload_json,previous_hash,event_hash)
            VALUES(?,?,?,?,?,?,?,?)
        """, (event_id, event_type, occurred_at, actor, subject, payload_json, previous_hash, event_hash))
        return {
            **material,
            "event_hash": event_hash
        }

    def register_device(self, serial: str, fingerprint: str, public_key_path: Path,
                        actor: str, metadata: Optional[Dict[str, Any]] = None,
                        replace_key: bool = False):
        serial = serial.upper()
        fingerprint = fingerprint.lower()
        if not SERIAL_RE.fullmatch(serial):
            raise ValueError("设备序列号必须为 10 位大写十六进制字符")
        if not FINGERPRINT_RE.fullmatch(fingerprint):
            raise ValueError("设备指纹必须为 64 位小写 SHA-256 十六进制字符")
        pem, key_id = self.load_device_public_key(public_key_path)
        metadata = metadata or {}
        metadata_json = canonical_json(metadata).decode("utf-8")
        now = utc_now()
        with self.connect() as con:
            existing = con.execute("SELECT * FROM devices WHERE serial=?", (serial,)).fetchone()
            if existing and not replace_key:
                if existing["fingerprint"] != fingerprint or existing["public_key_id"] != key_id:
                    raise ValueError("设备已注册且身份或公钥不同；如确需更新，请显式使用 --replace-key")
                return {"result": "ALREADY_REGISTERED", "serial": serial, "public_key_id": key_id}
            if existing:
                con.execute("""
                    UPDATE devices SET fingerprint=?, public_key_pem=?, public_key_id=?,
                    status='ACTIVE', updated_at=?, metadata_json=? WHERE serial=?
                """, (fingerprint, pem, key_id, now, metadata_json, serial))
                event_type = "DEVICE_KEY_REPLACED"
            else:
                con.execute("""
                    INSERT INTO devices(serial,fingerprint,public_key_pem,public_key_id,status,
                    registered_at,updated_at,metadata_json)
                    VALUES(?,?,?,?,?,?,?,?)
                """, (serial, fingerprint, pem, key_id, "ACTIVE", now, now, metadata_json))
                event_type = "DEVICE_REGISTERED"
            event = self._append_audit(con, event_type, actor, serial, {
                "serial": serial, "fingerprint": fingerprint, "public_key_id": key_id,
                "metadata": metadata
            })
        record = {
            "record_version": 1,
            "event": event_type,
            "serial": serial,
            "fingerprint": fingerprint,
            "device_public_key_id": key_id,
            "registered_at": now,
            "actor": actor,
            "audit_event_id": event["event_id"],
            "audit_event_hash": event["event_hash"],
            "metadata": metadata
        }
        record_path = self.records_dir / "registration" / (serial + "-" + now.replace(":", "").replace("-", "") + ".json")
        atomic_write(record_path, json.dumps(record, ensure_ascii=False, indent=2).encode("utf-8"), 0o600)
        return {"result": event_type, "serial": serial, "public_key_id": key_id, "record": str(record_path)}

    def register_device_public_key(self, serial: str, fingerprint: str, public_key_pem: str,
                                   actor: str, metadata: Optional[Dict[str, Any]] = None,
                                   replace_key: bool = False):
        """Enroll an Ed25519 public key obtained over a host-key-verified SSH session."""
        serial = str(serial).upper()
        fingerprint = str(fingerprint).lower()
        if not SERIAL_RE.fullmatch(serial) or not FINGERPRINT_RE.fullmatch(fingerprint):
            raise ValueError("设备序列号或硬件指纹格式无效")
        key = serialization.load_pem_public_key(public_key_pem.encode("ascii"))
        if not isinstance(key, Ed25519PublicKey):
            raise ValueError("设备公钥必须为 Ed25519")
        normalized = key.public_bytes(serialization.Encoding.PEM,
                                      serialization.PublicFormat.SubjectPublicKeyInfo).decode("ascii")
        raw = key.public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
        key_id = hashlib.sha256(raw).hexdigest()[:16]
        metadata = metadata or {}
        now = utc_now()
        with self.connect() as con:
            con.execute("BEGIN IMMEDIATE")
            prod = con.execute("SELECT fingerprint FROM production_devices WHERE serial=?", (serial,)).fetchone()
            if prod and prod["fingerprint"] != fingerprint:
                raise ValueError("设备公钥登记时 Fingerprint 与生产记录不一致")
            existing = con.execute("SELECT fingerprint,public_key_id,status FROM devices WHERE serial=?", (serial,)).fetchone()
            if existing and (existing["fingerprint"] != fingerprint or existing["public_key_id"] != key_id):
                if not replace_key:
                    raise ValueError("设备已登记不同的设备公钥；拒绝自动替换")
                con.execute("UPDATE devices SET fingerprint=?,public_key_pem=?,public_key_id=?,status='ACTIVE',updated_at=?,metadata_json=? WHERE serial=?",
                            (fingerprint, normalized, key_id, now, canonical_json(metadata).decode("utf-8"), serial))
                event_type = "DEVICE_KEY_REPLACED"
            elif existing:
                con.execute("UPDATE devices SET status='ACTIVE',updated_at=?,metadata_json=? WHERE serial=?",
                            (now, canonical_json(metadata).decode("utf-8"), serial))
                event_type = "DEVICE_KEY_ALREADY_REGISTERED"
            else:
                con.execute("INSERT INTO devices(serial,fingerprint,public_key_pem,public_key_id,status,registered_at,updated_at,metadata_json) VALUES(?,?,?,?,?,?,?,?)",
                            (serial, fingerprint, normalized, key_id, "ACTIVE", now, now,
                             canonical_json(metadata).decode("utf-8")))
                event_type = "DEVICE_KEY_REGISTERED"
            event = self._append_audit(con, event_type, actor, serial, {
                "serial": serial, "fingerprint": fingerprint, "public_key_id": key_id,
                "enrollment": "SSH_HOST_KEY_VERIFIED", "metadata": metadata})
        record = {"record_version": 1, "event": event_type, "serial": serial,
                  "fingerprint": fingerprint, "device_public_key_id": key_id,
                  "registered_at": now, "actor": actor,
                  "audit_event_id": event["event_id"], "audit_event_hash": event["event_hash"],
                  "metadata": metadata}
        record_path = self.records_dir / "device-key-enrollment" / (serial + "-" + now.replace(":", "").replace("-", "") + ".json")
        atomic_write(record_path, json.dumps(record, ensure_ascii=False, indent=2).encode("utf-8"), 0o600)
        return {"result": event_type, "serial": serial, "public_key_id": key_id,
                "record": str(record_path), "audit_event_id": event["event_id"],
                "audit_event_hash": event["event_hash"]}

    def get_device_public_key(self, serial: str):
        with self.connect() as con:
            row = con.execute("SELECT serial,fingerprint,public_key_pem,public_key_id,status FROM devices WHERE serial=?",
                              (str(serial).upper(),)).fetchone()
        return dict(row) if row else None

    def create_device_challenge(self, serial: str, fingerprint: str, purpose: str = "ENROLLMENT",
                                ttl_seconds: int = 120):
        import uuid
        serial = str(serial).upper(); fingerprint = str(fingerprint).lower()
        if purpose not in ("ENROLLMENT", "AUTHORIZATION"):
            raise ValueError("设备挑战用途无效")
        if not 1 <= int(ttl_seconds) <= 600:
            raise ValueError("设备挑战有效期必须在 1～600 秒之间")
        device = self.get_device_public_key(serial)
        if not device or device["status"] != "ACTIVE" or device["fingerprint"] != fingerprint:
            raise ValueError("设备公钥不存在、已禁用或 Fingerprint 不匹配")
        now_dt = datetime.now(timezone.utc).replace(microsecond=0)
        expires_dt = now_dt + __import__("datetime").timedelta(seconds=int(ttl_seconds))
        now = now_dt.isoformat().replace("+00:00", "Z")
        expires = expires_dt.isoformat().replace("+00:00", "Z")
        challenge = {"schema": "DLS-DEVICE-CHALLENGE-V1", "challenge_id": str(uuid.uuid4()),
                     "serial": serial, "fingerprint": fingerprint,
                     "nonce": __import__("secrets").token_hex(32), "purpose": purpose,
                     "issued_at": now, "expires_at": expires}
        with self.connect() as con:
            if purpose == "AUTHORIZATION":
                issued = con.execute("SELECT license_id,issued_at,delivery_status FROM issued_authorizations WHERE serial=?",
                                     (serial,)).fetchone()
                revoked = con.execute("SELECT revoked_at FROM authorization_revocations WHERE serial=?",
                                      (serial,)).fetchone()
                if not issued or issued["delivery_status"] != "DELIVERED" or (revoked and not timestamp_after(issued["issued_at"], revoked["revoked_at"])):
                    raise ValueError("设备当前没有已交付且未被撤销的授权，不能发起授权验证挑战")
                challenge["license_id"] = issued["license_id"]
            con.execute("DELETE FROM device_challenges WHERE expires_at < ?", (now,))
            con.execute("INSERT INTO device_challenges(challenge_id,serial,fingerprint,nonce,purpose,challenge_json,created_at,expires_at,used_at) VALUES(?,?,?,?,?,?,?,?,NULL)",
                        (challenge["challenge_id"], serial, fingerprint, challenge["nonce"], purpose,
                         canonical_json(challenge).decode("utf-8"), now, expires))
        return challenge

    def verify_device_challenge(self, challenge: Dict[str, Any], response: Dict[str, Any]):
        challenge_id = str(challenge.get("challenge_id", ""))
        with self.connect() as con:
            con.execute("BEGIN IMMEDIATE")
            row = con.execute("SELECT * FROM device_challenges WHERE challenge_id=?", (challenge_id,)).fetchone()
            if not row:
                raise ValueError("设备挑战不存在")
            if row["used_at"]:
                raise ValueError("设备挑战已使用，拒绝重放")
            if row["challenge_json"] != canonical_json(challenge).decode("utf-8"):
                raise ValueError("设备挑战内容不匹配")
            if datetime.now(timezone.utc) > datetime.fromisoformat(row["expires_at"].replace("Z", "+00:00")):
                raise ValueError("设备挑战已过期")
            if (response.get("challenge_id") != challenge_id or
                response.get("serial") != row["serial"] or
                response.get("fingerprint") != row["fingerprint"] or
                response.get("nonce") != row["nonce"]):
                raise ValueError("设备挑战响应字段不匹配")
            device = con.execute("SELECT public_key_pem,public_key_id,status,fingerprint FROM devices WHERE serial=?",
                                 (row["serial"],)).fetchone()
            if not device or device["status"] != "ACTIVE" or device["fingerprint"] != row["fingerprint"]:
                raise ValueError("设备公钥已禁用或设备指纹不匹配")
            if row["purpose"] == "AUTHORIZATION":
                issued = con.execute("SELECT license_id,issued_at FROM issued_authorizations WHERE serial=?",
                                     (row["serial"],)).fetchone()
                revoked = con.execute("SELECT revoked_at FROM authorization_revocations WHERE serial=?",
                                      (row["serial"],)).fetchone()
                if (not issued or challenge.get("license_id") != issued["license_id"] or
                    (revoked and not timestamp_after(issued["issued_at"], revoked["revoked_at"]))):
                    raise ValueError("设备当前没有与挑战绑定的有效重新授权记录")
            public_key = serialization.load_pem_public_key(device["public_key_pem"].encode("ascii"))
            if not isinstance(public_key, Ed25519PublicKey):
                raise ValueError("服务器保存的设备公钥类型无效")
            try:
                public_key.verify(base64.b64decode(response.get("signature", ""), validate=True),
                                  canonical_json(challenge))
            except Exception as exc:
                raise ValueError("设备 Ed25519 挑战应答验签失败") from exc
            now = utc_now()
            con.execute("UPDATE device_challenges SET used_at=? WHERE challenge_id=? AND used_at IS NULL",
                        (now, challenge_id))
            event = self._append_audit(con, "DEVICE_CHALLENGE_VERIFIED", "system", row["serial"], {
                "serial": row["serial"], "fingerprint": row["fingerprint"],
                "challenge_id": challenge_id, "purpose": row["purpose"],
                "device_key_id": device["public_key_id"]})
        return {"result": "DEVICE_CHALLENGE_VERIFIED", "serial": row["serial"],
                "purpose": row["purpose"], "device_key_id": device["public_key_id"],
                "verified_at": now, "audit_event_id": event["event_id"]}

    def mark_authorization_verified(self, serial: str, device_key_id: str):
        serial = str(serial).upper(); now = utc_now()
        with self.connect() as con:
            row = con.execute("SELECT license_id,delivery_status,fingerprint FROM issued_authorizations WHERE serial=?", (serial,)).fetchone()
            device = con.execute("SELECT public_key_id,status,fingerprint FROM devices WHERE serial=?", (serial,)).fetchone()
            if (not row or row["delivery_status"] != "DELIVERED" or not device or
                device["status"] != "ACTIVE" or device["public_key_id"] != device_key_id or
                device["fingerprint"] != row["fingerprint"]):
                raise ValueError("授权记录或设备公钥状态不匹配，不能标记验证成功")
            con.execute("UPDATE issued_authorizations SET device_verified_at=?,device_key_id=? WHERE serial=?",
                        (now, device_key_id, serial))
            event = self._append_audit(con, "DEVICE_AUTHORIZATION_VERIFIED", "system", serial, {
                "serial": serial, "license_id": row["license_id"], "device_key_id": device_key_id,
                "verified_at": now})
        return {"result": "DEVICE_AUTHORIZATION_VERIFIED", "serial": serial,
                "license_id": row["license_id"], "device_key_id": device_key_id,
                "verified_at": now, "audit_event_id": event["event_id"]}

    def revoke_authorization(self, serial: str, fingerprint: str, actor: str,
                             reason: str, ssh_host: str = ""):
        """Record a server-side authorization revocation for a verified SSH identity.

        This is a central deny/revocation record. It is not a substitute for the
        not-yet-deployed signed offline revocation protocol on devices.
        """
        serial = str(serial).upper()
        fingerprint = str(fingerprint).lower()
        if not SERIAL_RE.fullmatch(serial) or not FINGERPRINT_RE.fullmatch(fingerprint):
            raise ValueError("设备序列号或硬件指纹格式无效，拒绝撤销")
        now = precise_utc_now()
        with self.connect() as con:
            con.execute("BEGIN IMMEDIATE")
            prod = con.execute("SELECT fingerprint FROM production_devices WHERE serial=?", (serial,)).fetchone()
            device = con.execute("SELECT fingerprint,status FROM devices WHERE serial=?", (serial,)).fetchone()
            if not prod and not device:
                raise KeyError("服务端不存在该设备记录，不能撤销")
            known = prod["fingerprint"] if prod else device["fingerprint"]
            if known != fingerprint or (prod and device and device["fingerprint"] != fingerprint):
                raise ValueError("SSH 设备指纹与服务端记录不一致，拒绝撤销")
            existing = con.execute("SELECT fingerprint,revoked_at,actor,reason FROM authorization_revocations WHERE serial=?", (serial,)).fetchone()
            active_auth = con.execute("SELECT issued_at FROM issued_authorizations WHERE serial=?", (serial,)).fetchone()
            reauthorized_after_revocation = bool(existing and active_auth and timestamp_after(active_auth["issued_at"], existing["revoked_at"]))
            if existing and not reauthorized_after_revocation:
                if existing["fingerprint"] != fingerprint:
                    raise ValueError("已有撤销记录的设备指纹不一致")
                return {"result": "ALREADY_REVOKED", "serial": serial,
                        "revoked_at": existing["revoked_at"], "actor": existing["actor"],
                        "reason": existing["reason"]}
            if existing:
                con.execute("""UPDATE authorization_revocations SET fingerprint=?,revoked_at=?,actor=?,reason=?,
                    ssh_host=?,remote_archive_path=NULL WHERE serial=?""",
                    (fingerprint, now, actor, reason, ssh_host, serial))
            else:
                con.execute("""INSERT INTO authorization_revocations
                    (serial,fingerprint,revoked_at,actor,reason,ssh_host,remote_archive_path)
                    VALUES(?,?,?,?,?,?,NULL)""", (serial, fingerprint, now, actor, reason, ssh_host))
            if device:
                con.execute("UPDATE devices SET status='DISABLED',updated_at=? WHERE serial=?", (now, serial))
            self._append_audit(con, "DEVICE_AUTHORIZATION_REVOKED", actor, serial, {
                "serial": serial, "fingerprint": fingerprint, "reason": reason,
                "ssh_host": ssh_host, "revoked_at": now,
                "scope": "SERVER_DENYLIST_AND_DEVICE_REVOCATION_EVIDENCE"
            })
        record = {"record_version": 1, "event": "DEVICE_AUTHORIZATION_REVOKED",
                  "serial": serial, "fingerprint": fingerprint, "revoked_at": now,
                  "actor": actor, "reason": reason, "ssh_host": ssh_host}
        import uuid
        path = self.records_dir / "authorization-revocation" / (serial + "-" + now.replace(":", "").replace("-", "") + "-" + uuid.uuid4().hex[:8] + ".json")
        try:
            atomic_write(path, json.dumps(record, ensure_ascii=False, indent=2).encode("utf-8"), 0o600)
            record_path = str(path)
            record_error = None
        except OSError as exc:
            # The committed SQLite revocation row and audit event remain authoritative.
            record_path = None
            record_error = str(exc)
        return {"result": "AUTHORIZATION_REVOKED", "serial": serial,
                "revoked_at": now, "record": record_path, "record_error": record_error}

    def issue_reauthorization(self, serial: str, fingerprint: str, actor: str):
        """Create or retrieve a server-signed authorization for a revoked production device.

        The license is signed by the server Ed25519 key and is later verified by the
        separately deployed device agent. Device proof-of-possession is recorded separately.
        """
        import uuid
        serial = str(serial).upper()
        fingerprint = str(fingerprint).lower()
        if not SERIAL_RE.fullmatch(serial) or not FINGERPRINT_RE.fullmatch(fingerprint):
            raise ValueError("设备序列号或硬件指纹格式无效，拒绝重新授权")
        private_key = self.load_server_private()
        public_key = private_key.public_key()
        raw_public = public_key.public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
        key_id = hashlib.sha256(raw_public).hexdigest()[:16]
        with self.connect() as con:
            con.execute("BEGIN IMMEDIATE")
            prod = con.execute("SELECT fingerprint,hostname,n2n_ip,barcode FROM production_devices WHERE serial=?", (serial,)).fetchone()
            device = con.execute("SELECT fingerprint,status FROM devices WHERE serial=?", (serial,)).fetchone()
            if not prod and not device:
                raise KeyError("服务端不存在该设备记录，不能重新授权")
            known = prod["fingerprint"] if prod else device["fingerprint"]
            if known != fingerprint or (prod and device and device["fingerprint"] != fingerprint):
                raise ValueError("SSH 设备指纹与服务端记录不一致，拒绝重新授权")
            revoked = con.execute("SELECT fingerprint,revoked_at FROM authorization_revocations WHERE serial=?", (serial,)).fetchone()
            if not revoked or revoked["fingerprint"] != fingerprint:
                raise ValueError("该设备没有匹配的服务端撤销记录，不能使用重新授权流程")
            if not device or device["fingerprint"] != fingerprint or device["status"] != "ACTIVE":
                raise ValueError("设备 Ed25519 公钥尚未登记或处于禁用状态；请先完成设备密钥初始化/登记")
            existing = con.execute("SELECT * FROM issued_authorizations WHERE serial=?", (serial,)).fetchone()
            if existing and timestamp_after(existing["issued_at"], revoked["revoked_at"]):
                existing_payload = json.loads(existing["payload_json"])
                if existing_payload.get("device_verification") == "DEVICE_AGENT_ED25519_V1":
                    return {"result": "REAUTHORIZATION_ALREADY_ISSUED", "serial": serial,
                            "license": {"payload": existing_payload, "signature": existing["signature"]},
                            "license_id": existing["license_id"], "issued_at": existing["issued_at"],
                            "delivery_status": existing["delivery_status"], "key_id": existing["key_id"],
                            "device_verified_at": existing["device_verified_at"]}
            now = precise_utc_now()
            license_id = str(uuid.uuid4())
            payload = {
                "schema": "DLS-AUTHORIZATION-V1",
                "license_id": license_id,
                "serial": serial,
                "fingerprint": fingerprint,
                "hostname": prod["hostname"] if prod else "",
                "n2n_ip": prod["n2n_ip"] if prod else "",
                "barcode": prod["barcode"] if prod else "",
                "issued_at": now,
                "issuer": "Device License Server",
                "key_id": key_id,
                "authorization_status": "ACTIVE",
                "signature_algorithm": "Ed25519",
                "signature_encoding": "base64",
                "device_verification": "DEVICE_AGENT_ED25519_V1"
            }
            signature = base64.b64encode(private_key.sign(canonical_json(payload))).decode("ascii")
            con.execute("""INSERT INTO issued_authorizations
                (serial,license_id,fingerprint,payload_json,signature,key_id,issued_at,actor,delivery_status,delivered_at,device_verified_at,device_key_id)
                VALUES(?,?,?,?,?,?,?,?, 'PENDING',NULL,NULL,NULL)
                ON CONFLICT(serial) DO UPDATE SET license_id=excluded.license_id,
                fingerprint=excluded.fingerprint,payload_json=excluded.payload_json,
                signature=excluded.signature,key_id=excluded.key_id,issued_at=excluded.issued_at,
                actor=excluded.actor,delivery_status='PENDING',delivered_at=NULL,
                device_verified_at=NULL,device_key_id=NULL""",
                (serial, license_id, fingerprint, canonical_json(payload).decode("utf-8"), signature,
                 key_id, now, actor))
            if device:
                con.execute("UPDATE devices SET status='ACTIVE',updated_at=? WHERE serial=?", (now, serial))
            event = self._append_audit(con, "DEVICE_AUTHORIZATION_REISSUED", actor, serial, {
                "serial": serial, "fingerprint": fingerprint, "license_id": license_id,
                "issued_at": now, "key_id": key_id,
                "device_verification": "DEVICE_AGENT_ED25519_V1"
            })
        record = {"record_version": 1, "event": "DEVICE_AUTHORIZATION_REISSUED",
                  "license_id": license_id, "payload": payload, "signature": signature,
                  "actor": actor, "audit_event_id": event["event_id"],
                  "audit_event_hash": event["event_hash"]}
        record_path = self.records_dir / "authorization-issuance" / (serial + "-" + now.replace(":", "").replace("-", "") + "-" + license_id[:8] + ".json")
        atomic_write(record_path, json.dumps(record, ensure_ascii=False, indent=2).encode("utf-8"), 0o600)
        return {"result": "AUTHORIZATION_ISSUED", "serial": serial,
                "license": {"payload": payload, "signature": signature},
                "license_id": license_id, "issued_at": now, "delivery_status": "PENDING",
                "key_id": key_id, "record": str(record_path)}

    def issue_initial_authorization(self, serial: str, fingerprint: str, actor: str):
        """Issue the first authorization for an already registered production device.

        Device-key enrollment is deliberately a separate operation. This method
        requires an active, previously enrolled Ed25519 device key and never
        creates, replaces, or otherwise modifies that key.
        """
        import uuid
        serial = str(serial).upper()
        fingerprint = str(fingerprint).lower()
        if not SERIAL_RE.fullmatch(serial) or not FINGERPRINT_RE.fullmatch(fingerprint):
            raise ValueError("设备序列号或硬件指纹格式无效，拒绝首次授权")
        private_key = self.load_server_private()
        public_key = private_key.public_key()
        configured_public = self.load_server_public()
        configured_raw = configured_public.public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
        raw_public = public_key.public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
        if configured_raw != raw_public:
            raise ValueError("服务器 Ed25519 公私钥不匹配，拒绝首次授权签发")
        key_id = hashlib.sha256(raw_public).hexdigest()[:16]
        with self.connect() as con:
            con.execute("BEGIN IMMEDIATE")
            prod = con.execute("SELECT fingerprint,hostname,n2n_ip,barcode FROM production_devices WHERE serial=?",
                               (serial,)).fetchone()
            device = con.execute("SELECT fingerprint,status,public_key_id FROM devices WHERE serial=?",
                                 (serial,)).fetchone()
            if not prod:
                raise KeyError("服务端不存在该设备的生产注册记录，不能首次授权")
            if prod["fingerprint"] != fingerprint:
                raise ValueError("SSH 设备 Fingerprint 与服务端生产记录不一致，拒绝首次授权")
            if not device:
                raise ValueError("设备 Ed25519 公钥尚未独立登记；请先执行菜单 1 → 4")
            if device["fingerprint"] != fingerprint:
                raise ValueError("SSH 设备 Fingerprint 与服务端设备密钥记录不一致，拒绝首次授权")
            revoked = con.execute("SELECT fingerprint,revoked_at FROM authorization_revocations WHERE serial=?",
                                  (serial,)).fetchone()
            if revoked:
                raise ValueError("该设备存在授权撤销记录；首次授权入口拒绝处理，请使用菜单 1 → 3 重新授权")
            if device["status"] != "ACTIVE" or not device["public_key_id"]:
                raise ValueError("设备 Ed25519 公钥尚未独立登记或已禁用；请先执行菜单 1 → 4")
            existing = con.execute("SELECT * FROM issued_authorizations WHERE serial=?", (serial,)).fetchone()
            if existing:
                existing_payload = json.loads(existing["payload_json"])
                if (existing["fingerprint"] != fingerprint or
                        existing_payload.get("device_verification") != "DEVICE_AGENT_ED25519_V1"):
                    raise ValueError("设备已有不符合当前 Ed25519 验证协议的授权记录；为避免覆盖历史授权，停止首次签发")
                return {"result": "INITIAL_AUTHORIZATION_ALREADY_ISSUED", "serial": serial,
                        "license": {"payload": existing_payload, "signature": existing["signature"]},
                        "license_id": existing["license_id"], "issued_at": existing["issued_at"],
                        "delivery_status": existing["delivery_status"], "key_id": existing["key_id"],
                        "device_verified_at": existing["device_verified_at"]}
            now = precise_utc_now()
            license_id = str(uuid.uuid4())
            payload = {
                "schema": "DLS-AUTHORIZATION-V1",
                "license_id": license_id,
                "serial": serial,
                "fingerprint": fingerprint,
                "hostname": prod["hostname"],
                "n2n_ip": prod["n2n_ip"],
                "barcode": prod["barcode"],
                "issued_at": now,
                "issuer": "Device License Server",
                "key_id": key_id,
                "authorization_status": "ACTIVE",
                "signature_algorithm": "Ed25519",
                "signature_encoding": "base64",
                "device_verification": "DEVICE_AGENT_ED25519_V1"
            }
            signature = base64.b64encode(private_key.sign(canonical_json(payload))).decode("ascii")
            con.execute("""INSERT INTO issued_authorizations
                (serial,license_id,fingerprint,payload_json,signature,key_id,issued_at,actor,delivery_status,delivered_at,device_verified_at,device_key_id)
                VALUES(?,?,?,?,?,?,?,?, 'PENDING',NULL,NULL,NULL)""",
                (serial, license_id, fingerprint, canonical_json(payload).decode("utf-8"), signature,
                 key_id, now, actor))
            event = self._append_audit(con, "DEVICE_INITIAL_AUTHORIZATION_ISSUED", actor, serial, {
                "serial": serial, "fingerprint": fingerprint, "license_id": license_id,
                "issued_at": now, "key_id": key_id,
                "device_verification": "DEVICE_AGENT_ED25519_V1"})
        record = {"record_version": 1, "event": "DEVICE_INITIAL_AUTHORIZATION_ISSUED",
                  "license_id": license_id, "payload": payload, "signature": signature,
                  "actor": actor, "audit_event_id": event["event_id"],
                  "audit_event_hash": event["event_hash"]}
        record_path = self.records_dir / "authorization-issuance" / (
            serial + "-" + now.replace(":", "").replace("-", "") + "-" + license_id[:8] + ".json")
        atomic_write(record_path, json.dumps(record, ensure_ascii=False, indent=2).encode("utf-8"), 0o600)
        return {"result": "AUTHORIZATION_ISSUED", "serial": serial,
                "license": {"payload": payload, "signature": signature},
                "license_id": license_id, "issued_at": now, "delivery_status": "PENDING",
                "key_id": key_id, "record": str(record_path)}

    def mark_authorization_delivered(self, serial: str):
        now = utc_now()
        with self.connect() as con:
            cur = con.execute("UPDATE issued_authorizations SET delivery_status='DELIVERED',delivered_at=? WHERE serial=?", (now, str(serial).upper()))
            if cur.rowcount != 1:
                raise KeyError("找不到待交付的授权记录")
        return {"result": "AUTHORIZATION_DELIVERED", "serial": str(serial).upper(), "delivered_at": now}

    def update_revocation_archive(self, serial: str, archive_path: Optional[str]):
        with self.connect() as con:
            con.execute("UPDATE authorization_revocations SET remote_archive_path=? WHERE serial=?",
                        (archive_path, serial.upper()))

    def list_devices(self):
        with self.connect() as con:
            rows = con.execute("""
                SELECT serial,fingerprint,public_key_id,status,registered_at,updated_at
                FROM devices ORDER BY registered_at,serial
            """).fetchall()
        return [dict(r) for r in rows]

    def show_device(self, serial: str):
        with self.connect() as con:
            row = con.execute("SELECT * FROM devices WHERE serial=?", (serial.upper(),)).fetchone()
        if not row:
            raise KeyError("设备不存在")
        result = dict(row)
        result["metadata"] = json.loads(result.pop("metadata_json"))
        return result

    def audit_verify(self):
        with self.connect() as con:
            rows = con.execute("SELECT * FROM audit ORDER BY id").fetchall()
        previous = "0" * 64
        for row in rows:
            payload = json.loads(row["payload_json"])
            material = {
                "event_id": row["event_id"],
                "event_type": row["event_type"],
                "occurred_at": row["occurred_at"],
                "actor": row["actor"],
                "subject": row["subject"],
                "payload": payload,
                "previous_hash": previous
            }
            expected = hashlib.sha256(canonical_json(material)).hexdigest()
            if row["previous_hash"] != previous or row["event_hash"] != expected:
                return {"valid": False, "failed_event_id": row["event_id"], "checked": row["id"] - 1}
            previous = row["event_hash"]
        return {"valid": True, "checked": len(rows), "last_hash": previous}

    @staticmethod
    def _validate_product_fields(manufacturer, product_model, product_series, material_code, production_date):
        # Each product field and production date is independently optional.
        if production_date:
            try:
                if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", str(production_date)):
                    raise ValueError
                datetime.strptime(production_date, "%Y-%m-%d")
            except ValueError:
                raise ValueError("生产日期必须使用有效的 YYYY-MM-DD 格式")

    @staticmethod
    def _allocate_barcode(con, requested=None):
        if requested is not None:
            barcode = str(requested)
            if not re.fullmatch(r"[0-9]{10}", barcode):
                raise ValueError("自定义条形码必须为 10 位数字")
            if con.execute("SELECT 1 FROM barcode_registry WHERE barcode=?", (barcode,)).fetchone():
                raise ValueError("条形码已被分配，不能重复使用：" + barcode)
            return barcode, "CUSTOM"
        row = con.execute("SELECT next_value FROM barcode_sequence WHERE sequence_name='default'").fetchone()
        value = int(row["next_value"])
        while value <= 9999999999:
            barcode = "{:010d}".format(value)
            exists = con.execute("SELECT 1 FROM barcode_registry WHERE barcode=?", (barcode,)).fetchone()
            value += 1
            if not exists:
                con.execute("UPDATE barcode_sequence SET next_value=? WHERE sequence_name='default'", (value,))
                return barcode, "AUTO"
        raise OverflowError("10 位数字条形码已耗尽")

    def next_barcode_candidate(self):
        with self.connect() as con:
            row = con.execute("SELECT next_value FROM barcode_sequence WHERE sequence_name='default'").fetchone()
            value = int(row["next_value"])
            while value <= 9999999999:
                code = "{:010d}".format(value)
                if not con.execute("SELECT 1 FROM barcode_registry WHERE barcode=?", (code,)).fetchone():
                    return code
                value += 1
        raise OverflowError("10 位数字条形码已耗尽")

    def check_registration_conflicts(self, serial: str, hostname: str, n2n_ip: str, barcode: Optional[str] = None):
        """Read-only pre-commit conflict check; retired IPs remain reserved."""
        conflicts = []
        with self.connect() as con:
            row = con.execute("SELECT serial FROM production_devices WHERE hostname=?", (hostname,)).fetchone()
            if row and row["serial"] != serial:
                conflicts.append("hostname 已由设备 {} 使用".format(row["serial"]))
            row = con.execute("SELECT serial FROM ip_registry WHERE ip_cidr=?", (n2n_ip,)).fetchone()
            if row and row["serial"] != serial:
                conflicts.append("N2N IP 已分配或保留给设备 {}".format(row["serial"]))
            if barcode:
                row = con.execute("SELECT serial FROM barcode_registry WHERE barcode=?", (barcode,)).fetchone()
                if row and row["serial"] != serial:
                    conflicts.append("条形码已分配给设备 {}".format(row["serial"]))
        return conflicts

    def register_ssh_device(self, state: Dict[str, str], ssh_host: str, ssh_user: str,
                            ssh_port: int, ssh_identity_file: Optional[str], actor: str,
                            barcode: Optional[str] = None, manufacturer: Optional[str] = None,
                            product_model: Optional[str] = None, production_date: Optional[str] = None,
                            product_series: Optional[str] = None, material_code: Optional[str] = None,
                            confirm_hostname_change: bool = False,
                            allow_custom_country: bool = False,
                            region_code_mode: Optional[str] = None):
        from .ssh import parse_hostname_ip
        from .country import validate_hostname, COUNTRY_MAP

        country_code, _ = validate_hostname(state["HOSTNAME"].strip(), allow_custom=allow_custom_country)
        region_code_mode = (region_code_mode or ("CUSTOM" if allow_custom_country else "ISO")).upper()
        if region_code_mode not in ("ISO", "CUSTOM"):
            raise ValueError("区域码模式只能为 ISO 或 CUSTOM")
        if region_code_mode == "ISO" and country_code not in COUNTRY_MAP:
            raise ValueError("ISO 模式必须使用官方 ISO 3166-1 alpha-2 代码")
        serial = state["DEVICE_SERIAL"].upper()
        fingerprint = state["FINGERPRINT"].lower()
        hostname = state["HOSTNAME"].strip()
        n2n_ip = parse_hostname_ip(hostname, allow_custom_country=allow_custom_country)
        if not SERIAL_RE.fullmatch(serial) or not FINGERPRINT_RE.fullmatch(fingerprint):
            raise ValueError("设备序列号或硬件指纹格式无效")
        self._validate_product_fields(manufacturer, product_model, product_series, material_code, production_date)
        now = utc_now()
        product_fields = [str(x).strip() if x is not None else "" for x in (manufacturer, product_model, product_series, material_code)]
        product_id = None
        batch_id = None
        result = None
        with self.connect() as con:
            con.execute("BEGIN IMMEDIATE")
            if country_code not in COUNTRY_MAP:
                if not allow_custom_country:
                    raise ValueError("国家代码不是 ISO 3166-1 alpha-2 官方代码")
                con.execute("INSERT OR IGNORE INTO countries(alpha2,name_en) VALUES(?,?)",
                            (country_code, "Custom code ({})".format(country_code)))
            existing = con.execute("SELECT * FROM production_devices WHERE serial=?", (serial,)).fetchone()
            if existing:
                if existing["fingerprint"] != fingerprint:
                    raise ValueError("该硬件序列号已存在，但 fingerprint 不同；拒绝覆盖原设备记录")
                changed = existing["hostname"] != hostname or existing["n2n_ip"] != n2n_ip
                if changed and not confirm_hostname_change:
                    raise ValueError("设备 hostname/IP 与原记录不同；请核对后显式使用 --confirm-hostname-change")
                if barcode and barcode != existing["barcode"]:
                    raise ValueError("设备已绑定条形码；不允许通过重复注册更换条形码")
                # Existing registrations retain their original barcode. Product fields may be updated.
                product_fields_supplied = any(product_fields) or bool(production_date)
                if product_fields_supplied:
                    pkey = hashlib.sha256(canonical_json({
                        "manufacturer": product_fields[0], "product_model": product_fields[1],
                        "product_series": product_fields[2], "material_code": product_fields[3]
                    })).hexdigest()
                    con.execute("INSERT OR IGNORE INTO products(product_key,manufacturer,product_model,product_series,material_code,created_at) VALUES(?,?,?,?,?,?)",
                                (pkey, *product_fields, now))
                    product_id = con.execute("SELECT id FROM products WHERE product_key=?", (pkey,)).fetchone()["id"]
                    batch_id = existing["batch_id"] if product_id == existing["product_id"] else None
                    if production_date:
                        con.execute("INSERT OR IGNORE INTO production_batches(product_id,production_date,created_at) VALUES(?,?,?)",
                                    (product_id, production_date, now))
                        batch_id = con.execute("SELECT id FROM production_batches WHERE product_id=? AND production_date=?",
                                               (product_id, production_date)).fetchone()["id"]
                else:
                    product_id = existing["product_id"]
                    batch_id = existing["batch_id"]
                if changed:
                    con.execute("UPDATE ip_registry SET status='RETIRED',retired_at=? WHERE serial=? AND status='ACTIVE'", (now, serial))
                    conflict = con.execute("SELECT serial FROM ip_registry WHERE ip_cidr=?", (n2n_ip,)).fetchone()
                    if conflict and conflict["serial"] != serial:
                        raise ValueError("目标 n2n IP 已被其他设备占用：" + n2n_ip)
                    con.execute("INSERT OR IGNORE INTO ip_registry(ip_cidr,serial,hostname,status,assigned_at) VALUES(?,?,?,'ACTIVE',?)",
                                (n2n_ip, serial, hostname, now))
                    con.execute("UPDATE ip_registry SET status='ACTIVE',retired_at=NULL,hostname=? WHERE ip_cidr=? AND serial=?",
                                (hostname, n2n_ip, serial))
                con.execute("UPDATE production_devices SET hostname=?,country_code=?,region_code_mode=?,n2n_ip=?,product_id=?,batch_id=?,identity_status=?,ssh_host=?,ssh_user=?,ssh_port=?,ssh_identity_file=?,updated_at=?,hardware_json=? WHERE serial=?",
                            (hostname, country_code, region_code_mode, n2n_ip, product_id, batch_id, state.get("STATUS", "PENDING_AUTH"),
                             ssh_host, ssh_user, int(ssh_port), ssh_identity_file, now,
                             canonical_json(state).decode("utf-8"), serial))
                event_type = "PRODUCTION_DEVICE_RECONNECTED" if not changed else "PRODUCTION_DEVICE_HOSTNAME_CHANGED"
                result = {"result": "ALREADY_REGISTERED", "serial": serial,
                          "barcode": existing["barcode"], "hostname": hostname, "n2n_ip": n2n_ip}
            else:
                # Reserve the IP before committing; retired allocations remain reserved permanently.
                ip_owner = con.execute("SELECT serial FROM ip_registry WHERE ip_cidr=?", (n2n_ip,)).fetchone()
                if ip_owner:
                    raise ValueError("n2n IP 已分配或曾被保留，不能自动复用：{}（设备 {}）".format(n2n_ip, ip_owner["serial"]))
                barcode_value, allocation_source = self._allocate_barcode(con, barcode)
                if any(product_fields) or production_date:
                    pkey = hashlib.sha256(canonical_json({
                        "manufacturer": product_fields[0], "product_model": product_fields[1],
                        "product_series": product_fields[2], "material_code": product_fields[3]
                    })).hexdigest()
                    con.execute("INSERT OR IGNORE INTO products(product_key,manufacturer,product_model,product_series,material_code,created_at) VALUES(?,?,?,?,?,?)",
                                (pkey, *product_fields, now))
                    product_id = con.execute("SELECT id FROM products WHERE product_key=?", (pkey,)).fetchone()["id"]
                    if production_date:
                        con.execute("INSERT OR IGNORE INTO production_batches(product_id,production_date,created_at) VALUES(?,?,?)",
                                    (product_id, production_date, now))
                        batch_id = con.execute("SELECT id FROM production_batches WHERE product_id=? AND production_date=?",
                                               (product_id, production_date)).fetchone()["id"]
                con.execute("INSERT INTO barcode_registry(barcode,serial,allocation_source,assigned_at) VALUES(?,?,?,?)",
                            (barcode_value, serial, allocation_source, now))
                con.execute("INSERT INTO ip_registry(ip_cidr,serial,hostname,status,assigned_at) VALUES(?,?,?,'ACTIVE',?)",
                            (n2n_ip, serial, hostname, now))
                con.execute("INSERT INTO production_devices(serial,fingerprint,hostname,n2n_ip,barcode,product_id,batch_id,identity_status,ssh_host,ssh_user,ssh_port,ssh_identity_file,registered_at,updated_at,hardware_json,country_code,region_code_mode) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                            (serial, fingerprint, hostname, n2n_ip, barcode_value, product_id, batch_id,
                             state.get("STATUS", "PENDING_AUTH"), ssh_host, ssh_user, int(ssh_port),
                             ssh_identity_file, now, now, canonical_json(state).decode("utf-8"), country_code, region_code_mode))
                event_type = "PRODUCTION_DEVICE_REGISTERED"
                result = {"result": event_type, "serial": serial, "barcode": barcode_value,
                          "barcode_source": allocation_source, "hostname": hostname, "n2n_ip": n2n_ip}
            self._append_audit(con, event_type, actor, serial, {
                "serial": serial, "fingerprint": fingerprint, "hostname": hostname,
                "n2n_ip": n2n_ip, "barcode": result["barcode"], "region_code": country_code,
                "region_code_mode": region_code_mode, "ssh_host": ssh_host,
                "ssh_user": ssh_user, "ssh_port": int(ssh_port), "identity_status": state.get("STATUS", "PENDING_AUTH")
            })
        # Human-readable immutable registration snapshot; SQLite remains authoritative.
        record = {
            "record_version": 1, "event": event_type, "occurred_at": now,
            "actor": actor, "serial": serial, "fingerprint": fingerprint,
            "barcode": result["barcode"], "hostname": hostname, "n2n_ip": n2n_ip,
            "region_code": country_code, "region_code_mode": region_code_mode,
            "identity_status": state.get("STATUS", "PENDING_AUTH"),
            "ssh": {"host": ssh_host, "user": ssh_user, "port": int(ssh_port)},
            "product": {"manufacturer": manufacturer, "product_model": product_model,
                        "production_date": production_date, "product_series": product_series,
                        "material_code": material_code},
            "hardware": state
        }
        import uuid
        record_path = self.records_dir / "production-registration" / (serial + "-" + now.replace(":", "").replace("-", "") + "-" + uuid.uuid4().hex[:8] + ".json")
        atomic_write(record_path, json.dumps(record, ensure_ascii=False, indent=2).encode("utf-8"), 0o600)
        result["record"] = str(record_path)
        return result

    def preflight_device(self, state: Dict[str, Any]) -> Dict[str, Any]:
        """Cross-check SSH identity, central revocation and recorded device verification."""
        serial = str(state.get("DEVICE_SERIAL", "")).upper()
        fingerprint = str(state.get("FINGERPRINT", "")).lower()
        with self.connect() as con:
            row = con.execute("SELECT serial,fingerprint,status,public_key_id FROM devices WHERE serial=?", (serial,)).fetchone()
            prod = con.execute("SELECT serial,fingerprint,identity_status,hostname,n2n_ip,barcode,country_code,region_code_mode FROM production_devices WHERE serial=?", (serial,)).fetchone()
            by_fp = con.execute("SELECT serial,fingerprint,status FROM devices WHERE fingerprint=?", (fingerprint,)).fetchone()
            revoked = con.execute("SELECT fingerprint,revoked_at FROM authorization_revocations WHERE serial=?", (serial,)).fetchone()
            issued = con.execute("SELECT license_id,fingerprint,issued_at,delivery_status,key_id,device_verified_at,device_key_id FROM issued_authorizations WHERE serial=?", (serial,)).fetchone()
        if not SERIAL_RE.fullmatch(serial) or not FINGERPRINT_RE.fullmatch(fingerprint):
            return {"status":"IDENTITY_INVALID","registration":"BLOCKED","authorization":"NOT_VERIFIED"}
        if by_fp and by_fp["serial"] != serial:
            return {"status":"IDENTITY_CONFLICT","registration":"BLOCKED","authorization":"NOT_VERIFIED","server_serial":by_fp["serial"]}
        if row and row["fingerprint"] != fingerprint:
            return {"status":"IDENTITY_MISMATCH","registration":"BLOCKED","authorization":"NOT_VERIFIED"}
        current_issued = bool(row and row["status"] == "ACTIVE" and issued and
                              issued["fingerprint"] == fingerprint and
                              (not revoked or timestamp_after(issued["issued_at"], revoked["revoked_at"])))
        if revoked and not current_issued:
            if revoked["fingerprint"] != fingerprint:
                return {"status":"IDENTITY_MISMATCH","registration":"BLOCKED","authorization":"NOT_VERIFIED"}
            return {"status":"AUTHORIZATION_REVOKED","registration":"BLOCKED","authorization":"REVOKED","revoked_at":revoked["revoked_at"]}
        if current_issued:
            verified = bool(issued["device_verified_at"] and issued["device_key_id"])
            pending_status = "REAUTHORIZED_PENDING_DEVICE_VERIFICATION" if revoked else "REGISTERED_PENDING_AUTH_VERIFICATION"
            return {"status":"AUTHORIZED" if verified else pending_status,
                    "registration":"ALREADY_REGISTERED",
                    "authorization":"VALIDATED_BY_DEVICE" if verified else "SIGNED_PENDING_DEVICE_VERIFICATION",
                    "license_id":issued["license_id"], "issued_at":issued["issued_at"],
                    "delivery_status":issued["delivery_status"], "key_id":issued["key_id"],
                    "device_verified_at":issued["device_verified_at"],
                    "device_key_id":issued["device_key_id"],
                    "revoked_at":revoked["revoked_at"] if revoked else None}
        if row and row["status"] == "DISABLED":
            return {"status":"SERVER_DEVICE_DISABLED","registration":"BLOCKED","authorization":"REVOKED_OR_DISABLED"}
        if prod and prod["fingerprint"] != fingerprint:
            return {"status":"IDENTITY_MISMATCH","registration":"BLOCKED","authorization":"NOT_VERIFIED"}
        # Do not infer authorization from identity.state STATUS or JSON presence.
        if row and prod:
            return {"status":"REGISTERED_PENDING_AUTH_VERIFICATION","registration":"ALREADY_REGISTERED","authorization":"NOT_VERIFIABLE_IN_2_4_0_BASELINE","barcode":prod["barcode"],"hostname":prod["hostname"],"n2n_ip":prod["n2n_ip"],"region_code":prod["country_code"],"region_code_mode":prod["region_code_mode"]}
        if row:
            return {"status":"SERVER_DEVICE_RECORD_ONLY","registration":"BLOCKED","authorization":"NOT_VERIFIABLE_IN_2_4_0_BASELINE"}
        if prod:
            return {"status":"PRODUCTION_RECORD_ONLY","registration":"BLOCKED","authorization":"NOT_VERIFIABLE_IN_2_4_0_BASELINE","barcode":prod["barcode"],"hostname":prod["hostname"],"n2n_ip":prod["n2n_ip"]}
        return {"status":"NOT_REGISTERED","registration":"NEW_DEVICE_CANDIDATE","authorization":"NOT_AUTHORIZED"}

    def list_production_devices(self):
        with self.connect() as con:
            rows = con.execute("""SELECT d.serial,d.barcode,d.hostname,d.country_code,d.region_code_mode,c.name_en AS country_name,
                d.n2n_ip,d.identity_status,d.registered_at,d.updated_at
                FROM production_devices d LEFT JOIN countries c ON c.alpha2=d.country_code
                ORDER BY d.registered_at,d.serial""").fetchall()
        return [dict(row) for row in rows]

    def show_production_device(self, serial: str):
        with self.connect() as con:
            row = con.execute("""SELECT d.*,c.name_en AS country_name,p.manufacturer,p.product_model,p.product_series,p.material_code,
                b.production_date FROM production_devices d
                LEFT JOIN countries c ON c.alpha2=d.country_code
                LEFT JOIN products p ON p.id=d.product_id
                LEFT JOIN production_batches b ON b.id=d.batch_id WHERE d.serial=?""", (serial.upper(),)).fetchone()
        if not row:
            raise KeyError("生产设备记录不存在")
        result = dict(row)
        result["hardware"] = json.loads(result.pop("hardware_json"))
        return result

    def export_server_public_key(self, destination: Path):
        _, public_path = self.server_key_paths()
        if not public_path.is_file():
            raise FileNotFoundError("服务器公钥不存在，请先执行 dls server-keygen")
        atomic_write(destination, public_path.read_bytes(), 0o644)
        return str(destination)
