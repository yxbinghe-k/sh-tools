#!/usr/bin/env python3
"""Small RK3588-side DLS verifier/Ed25519 challenge agent (Python stdlib + OpenSSL)."""
from __future__ import print_function
import base64
import datetime
import hashlib
import json
import os
import platform
import re
import glob
import subprocess
import sys
import tempfile

ROOT = "/var/lib/rk3588-device-id"
AUTH_PATH = os.path.join(ROOT, "authorization.json")
STATE_PATH = os.path.join(ROOT, "identity.state")
PRIVATE_KEY_PATH = os.path.join(ROOT, "device-ed25519-private.pem")
PUBLIC_KEY_PATH = os.path.join(ROOT, "device-ed25519-public.pem")
SERVER_PUBLIC_KEY_PATH = "/etc/device-license/server-ed25519-public.pem"


def canonical_json(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")


def read_only_identity():
    """Match the SSH_READONLY_V1 fingerprint without installing stage-one files."""
    def read(paths):
        for candidate in paths:
            try:
                with open(candidate, "r", encoding="utf-8", errors="replace") as stream:
                    value = stream.read().strip()
                if value:
                    return value
            except OSError:
                pass
        return ""
    cpu = read(["/sys/devices/soc0/serial_number", "/proc/device-tree/serial-number",
                "/sys/firmware/devicetree/base/serial-number"])
    model = read(["/proc/device-tree/model", "/sys/firmware/devicetree/base/model"])
    soc = read(["/sys/devices/soc0/machine", "/sys/devices/soc0/family"])
    board = read(["/sys/firmware/devicetree/base/compatible"])
    mem = read(["/proc/meminfo"])
    ram_kb = 0
    match = re.search(r"^MemTotal:\s+(\d+)", mem, re.M)
    if match:
        ram_kb = int(match.group(1))
    emmc = ""
    for candidate in glob.glob("/sys/class/block/mmcblk*/device/cid"):
        if re.search(r"mmcblk\d+/device/cid$", candidate):
            emmc = read([candidate])
            if emmc:
                break
    raw = {"CPU_SERIAL": cpu, "SOC_MODEL": soc or platform.machine(),
           "BOARD_MODEL": model or board or "unknown", "RAM_TYPE": "unknown",
           "RAM_SIZE_GIB": str(round(ram_kb / 1024 / 1024, 2)) if ram_kb else "unknown",
           "EMMC_CID": emmc or "unknown"}
    fingerprint = hashlib.sha256(json.dumps(raw, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
    return {"DEVICE_SERIAL": fingerprint[:10].upper(), "FINGERPRINT": fingerprint,
            "IDENTITY_SOURCE": "SSH_READONLY_V1", **raw}


def read_state(path=STATE_PATH):
    if not os.path.isfile(path):
        return read_only_identity()
    result = {}
    with open(path, "r", encoding="utf-8") as stream:
        for line in stream:
            if "=" in line:
                key, value = line.split("=", 1)
                result[key.strip()] = value.strip()
    if not result.get("DEVICE_SERIAL") or not result.get("FINGERPRINT"):
        raise ValueError("DEVICE_IDENTITY_STATE_INVALID")
    result["DEVICE_SERIAL"] = result["DEVICE_SERIAL"].upper()
    result["FINGERPRINT"] = result["FINGERPRINT"].lower()
    result["IDENTITY_SOURCE"] = "STATE"
    return result


def run_openssl(args):
    return subprocess.run(["openssl"] + list(args), stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, check=True)


def verify_authorization(auth_path=AUTH_PATH, state_path=STATE_PATH,
                         server_public_key_path=SERVER_PUBLIC_KEY_PATH):
    with open(auth_path, "r", encoding="utf-8") as stream:
        document = json.load(stream)
    payload = document.get("payload")
    signature_text = document.get("signature")
    if not isinstance(payload, dict) or payload.get("schema") != "DLS-AUTHORIZATION-V1":
        raise ValueError("AUTHORIZATION_FORMAT_INVALID")
    if not isinstance(signature_text, str) or not signature_text:
        raise ValueError("AUTHORIZATION_SIGNATURE_MISSING")
    state = read_state(state_path)
    if payload.get("serial") != state.get("DEVICE_SERIAL", "").upper():
        raise ValueError("AUTHORIZATION_SERIAL_MISMATCH")
    if payload.get("fingerprint") != state.get("FINGERPRINT", "").lower():
        raise ValueError("AUTHORIZATION_FINGERPRINT_MISMATCH")
    if payload.get("signature_algorithm") != "Ed25519" or payload.get("signature_encoding") != "base64":
        raise ValueError("AUTHORIZATION_ALGORITHM_UNSUPPORTED")
    if payload.get("authorization_status") != "ACTIVE":
        raise ValueError("AUTHORIZATION_NOT_ACTIVE")
    with open(server_public_key_path, "rb") as stream:
        public_pem = stream.read()
    with tempfile.TemporaryDirectory(prefix="dls-verify-") as temp:
        message_path = os.path.join(temp, "payload.json")
        signature_path = os.path.join(temp, "signature.bin")
        with open(message_path, "wb") as stream:
            stream.write(canonical_json(payload))
        with open(signature_path, "wb") as stream:
            stream.write(base64.b64decode(signature_text, validate=True))
        run_openssl(["pkeyutl", "-verify", "-pubin", "-inkey", server_public_key_path,
                     "-rawin", "-in", message_path, "-sigfile", signature_path])
    raw_public = run_openssl(["pkey", "-pubin", "-in", server_public_key_path, "-outform", "DER"]).stdout
    key_id = hashlib.sha256(raw_public[-32:]).hexdigest()[:16]
    if payload.get("key_id") != key_id:
        raise ValueError("AUTHORIZATION_KEY_ID_MISMATCH")

    # A local revocation record blocks an older license. A later reissued license
    # supersedes it; the central server remains authoritative for current status.
    revocation_dir = os.path.join(ROOT, "history", "revoked-authorization")
    latest_revoked = None
    if os.path.isdir(revocation_dir):
        for name in os.listdir(revocation_dir):
            if not name.startswith("revocation-") or not name.endswith(".json"):
                continue
            try:
                with open(os.path.join(revocation_dir, name), "r", encoding="utf-8") as stream:
                    record = json.load(stream)
                if record.get("serial") == payload.get("serial"):
                    stamp = record.get("revoked_at") or record.get("recorded_at")
                    if stamp and (latest_revoked is None or stamp > latest_revoked):
                        latest_revoked = stamp
            except (OSError, ValueError):
                continue
    issued_at = payload.get("issued_at", "")
    if latest_revoked and issued_at <= latest_revoked:
        raise ValueError("AUTHORIZATION_REVOKED_LOCALLY")
    return {"result": "AUTHORIZATION_VALID", "serial": payload["serial"],
            "fingerprint": payload["fingerprint"], "license_id": payload.get("license_id"),
            "key_id": key_id, "issued_at": issued_at,
            "signature_verification": "ED25519_VALID",
            "local_revocation_evidence": latest_revoked}


def sign_challenge(challenge, private_key_path=PRIVATE_KEY_PATH, state_path=STATE_PATH):
    if not isinstance(challenge, dict) or challenge.get("schema") != "DLS-DEVICE-CHALLENGE-V1":
        raise ValueError("CHALLENGE_FORMAT_INVALID")
    if os.path.islink(private_key_path) or not os.path.isfile(private_key_path):
        raise ValueError("DEVICE_PRIVATE_KEY_NOT_FOUND_OR_INVALID")
    private_stat = os.stat(private_key_path)
    if private_stat.st_uid != 0 or private_stat.st_mode & 0o077:
        raise ValueError("DEVICE_PRIVATE_KEY_PERMISSIONS_INVALID")
    state = read_state(state_path)
    if challenge.get("serial") != state.get("DEVICE_SERIAL", "").upper() or challenge.get("fingerprint") != state.get("FINGERPRINT", "").lower():
        raise ValueError("CHALLENGE_DEVICE_IDENTITY_MISMATCH")
    # The server enforces challenge expiry. Device clock skew must not prevent
    # signing a fresh challenge; the exact expiry timestamp is itself signed.
    with tempfile.TemporaryDirectory(prefix="dls-challenge-") as temp:
        message_path = os.path.join(temp, "challenge.json")
        signature_path = os.path.join(temp, "signature.bin")
        with open(message_path, "wb") as stream:
            stream.write(canonical_json(challenge))
        run_openssl(["pkeyutl", "-sign", "-inkey", private_key_path,
                     "-rawin", "-in", message_path, "-out", signature_path])
        with open(signature_path, "rb") as stream:
            signature = base64.b64encode(stream.read()).decode("ascii")
    return {"challenge_id": challenge["challenge_id"], "serial": challenge["serial"],
            "fingerprint": challenge["fingerprint"], "nonce": challenge["nonce"],
            "signature": signature}


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    try:
        if not argv:
            raise ValueError("usage: dls-device-agent verify|sign-challenge|verify-and-sign [challenge-base64]")
        action = argv[0]
        if action == "verify":
            result = verify_authorization()
        elif action in ("sign-challenge", "verify-and-sign"):
            if len(argv) != 2:
                raise ValueError("CHALLENGE_ARGUMENT_REQUIRED")
            challenge = json.loads(base64.b64decode(argv[1], validate=True).decode("utf-8"))
            if action == "verify-and-sign":
                verification = verify_authorization()
                if challenge.get("purpose") != "AUTHORIZATION" or challenge.get("license_id") != verification.get("license_id"):
                    raise ValueError("CHALLENGE_LICENSE_BINDING_MISMATCH")
            else:
                verification = None
            signed = sign_challenge(challenge)
            result = {"result": "DEVICE_CHALLENGE_SIGNED", "verification": verification,
                      "response": signed}
        else:
            raise ValueError("UNKNOWN_ACTION")
        print(json.dumps(result, ensure_ascii=False, sort_keys=True))
        return 0
    except Exception as exc:
        print(json.dumps({"result": "DEVICE_AGENT_ERROR", "error": str(exc)}, ensure_ascii=False))
        return 2


if __name__ == "__main__":
    sys.exit(main())
