from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path

from .core import LicenseStore, utc_now
from .ssh import fetch_device_over_ssh


DEFAULT_ROOT = Path(os.environ.get("DLS_ROOT", "/opt/device-license"))


def output(value):
    print(json.dumps(value, ensure_ascii=False, indent=2))


def build_parser():
    p = argparse.ArgumentParser(
        prog="dls",
        description="Device License Server administration CLI (2.4.0 Ed25519 device authorization)"
    )
    p.add_argument("--root", type=Path, default=DEFAULT_ROOT,
                   help="数据根目录，默认 /opt/device-license")
    sub = p.add_subparsers(dest="command", required=False)

    sub.add_parser("init", help="初始化目录和 SQLite 数据库")
    kg = sub.add_parser("server-keygen", help="生成 Ed25519 服务器签名密钥")
    kg.add_argument("--force", action="store_true", help="备份旧私钥后轮换；旧签发物仍需旧公钥验证")

    reg = sub.add_parser("device-register", help="注册设备及其 Ed25519 公钥")
    reg.add_argument("--serial", required=True)
    reg.add_argument("--fingerprint", required=True)
    reg.add_argument("--public-key", required=True, type=Path)
    reg.add_argument("--actor", default=os.environ.get("SUDO_USER") or os.environ.get("USER") or "unknown")
    reg.add_argument("--metadata", help="附加设备元数据 JSON 对象")
    reg.add_argument("--replace-key", action="store_true",
                     help="明确允许替换已注册设备公钥/身份")

    sub.add_parser("device-list", help="列出已注册设备")
    show = sub.add_parser("device-show", help="查看设备详情")
    show.add_argument("--serial", required=True)

    exp = sub.add_parser("export-public-key", help="导出服务器验签公钥")
    exp.add_argument("--output", required=True, type=Path)

    audit = sub.add_parser("audit-verify", help="验证审计哈希链完整性")

    sshreg = sub.add_parser("device-register-ssh", help="通过 SSH 读取 RK3588 身份并注册生产设备")
    sshreg.add_argument("--host", required=True, help="设备 SSH 地址或主机名")
    sshreg.add_argument("--user", default="root")
    sshreg.add_argument("--port", type=int, default=22)
    sshreg.add_argument("--identity-file", type=Path, help="SSH 私钥文件")
    sshreg.add_argument("--auth", choices=("key", "password"), default="key", help="SSH 认证方式")
    sshreg.add_argument("--barcode", help="自定义 10 位数字条形码；不提供则自动递增")
    sshreg.add_argument("--manufacturer")
    sshreg.add_argument("--product-model")
    sshreg.add_argument("--production-date", help="YYYY-MM-DD")
    sshreg.add_argument("--product-series")
    sshreg.add_argument("--material-code")
    sshreg.add_argument("--actor", default=os.environ.get("SUDO_USER") or os.environ.get("USER") or "unknown")
    sshreg.add_argument("--confirm-hostname-change", action="store_true",
                        help="确认允许更新已注册设备的 hostname/IP；旧 IP 仍保留不复用")
    sshreg.add_argument("--allow-custom-country", action="store_true",
                        help="允许 hostname 使用非 ISO 官方分配的自定义两位代码")

    sub.add_parser("production-device-list", help="列出生产设备")
    pshow = sub.add_parser("production-device-show", help="查看生产设备详情")
    pshow.add_argument("--serial", required=True)
    web = sub.add_parser("web", help="启动只读 Web 查询服务")
    web.add_argument("--host", default="127.0.0.1")
    web.add_argument("--port", type=int, default=8080)
    cfg = sub.add_parser("device-configure-ssh", help="通过 SSH 设置 hostnamectl 和 edge.conf 地址")
    cfg.add_argument("--host", required=True)
    cfg.add_argument("--user", default="root")
    cfg.add_argument("--port", type=int, default=22)
    cfg.add_argument("--hostname", required=True, help="例如 JP-120")
    cfg.add_argument("--identity-file", type=Path)
    cfg.add_argument("--auth", choices=("key", "password"), default="key")
    cfg.add_argument("--edge-conf", default="/etc/n2n/edge.conf")
    cfg.add_argument("--allow-custom-country", action="store_true",
                     help="允许 hostname 使用非 ISO 官方分配的自定义两位代码")
    return p


def main():
    parser = build_parser()
    args = parser.parse_args()
    if not args.command:
        from .interactive import run_menu
        return run_menu(args.root)
    try:
        store = LicenseStore(args.root)
        if args.command == "init":
            output({"result": "INITIALIZED", "root": str(args.root), "database": str(store.db_path)})
        elif args.command == "server-keygen":
            output({"result": "KEY_GENERATED", **store.server_keygen(force=args.force)})
        elif args.command == "device-register":
            metadata = json.loads(args.metadata) if args.metadata else {}
            if not isinstance(metadata, dict):
                raise ValueError("--metadata 必须是 JSON 对象")
            output(store.register_device(args.serial, args.fingerprint, args.public_key,
                                         args.actor, metadata, args.replace_key))
        elif args.command == "device-list":
            output({"devices": store.list_devices()})
        elif args.command == "device-show":
            output(store.show_device(args.serial))
        elif args.command == "export-public-key":
            output({"result": "EXPORTED", "path": store.export_server_public_key(args.output)})
        elif args.command == "audit-verify":
            result = store.audit_verify()
            output(result)
            if not result["valid"]:
                return 2
        elif args.command == "device-register-ssh":
            password = None
            if args.auth == "password":
                import getpass
                password = getpass.getpass("SSH 密码（不会保存）：")
            state = fetch_device_over_ssh(args.host, args.user, args.port, args.identity_file,
                                          password=password)
            output(store.register_ssh_device(
                state=state, ssh_host=args.host, ssh_user=args.user, ssh_port=args.port,
                ssh_identity_file=str(args.identity_file) if args.identity_file else None,
                actor=args.actor, barcode=args.barcode, manufacturer=args.manufacturer,
                product_model=args.product_model, production_date=args.production_date,
                product_series=args.product_series, material_code=args.material_code,
                confirm_hostname_change=args.confirm_hostname_change,
                allow_custom_country=args.allow_custom_country))
        elif args.command == "production-device-list":
            output({"devices": store.list_production_devices()})
        elif args.command == "production-device-show":
            output(store.show_production_device(args.serial))
        elif args.command == "web":
            from .web import serve
            serve(args.root, args.host, args.port)
        elif args.command == "device-configure-ssh":
            password = None
            if args.auth == "password":
                import getpass
                password = getpass.getpass("SSH 密码（不会保存）：")
            from .remote import configure_device
            output(configure_device(args.host, args.user, args.port, args.hostname,
                                    password=password,
                                    identity_file=str(args.identity_file) if args.identity_file else None,
                                    edge_conf=args.edge_conf,
                                    allow_custom_country=args.allow_custom_country))
        return 0
    except Exception as exc:
        print("ERROR: " + str(exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
