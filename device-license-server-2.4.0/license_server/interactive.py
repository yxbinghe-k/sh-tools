from __future__ import annotations
import getpass
import json
import os
import re
from datetime import date
from pathlib import Path
from .core import LicenseStore, atomic_write
from .ssh import fetch_device_over_ssh, parse_hostname_ip
from .country import validate_hostname, COUNTRY_MAP


def _show(value):
    print(json.dumps(value, ensure_ascii=False, indent=2))




def _enroll_and_prove_device_key(store, host, user, port, identity, password, state, actor):
    from .ssh import enroll_device_agent_over_ssh, run_device_agent_over_ssh
    public_key_path = store.server_key_paths()[1]
    if not public_key_path.is_file():
        raise FileNotFoundError("服务器 Ed25519 公钥不存在，请先执行主菜单 6 生成服务器密钥")
    private_key = store.load_server_private()
    public_key = store.load_server_public()
    from cryptography.hazmat.primitives import serialization
    private_raw = private_key.public_key().public_bytes(serialization.Encoding.Raw,
        serialization.PublicFormat.Raw)
    public_raw = public_key.public_bytes(serialization.Encoding.Raw,
        serialization.PublicFormat.Raw)
    if private_raw != public_raw:
        raise ValueError("服务器 Ed25519 公私钥不匹配；停止设备密钥部署和授权签发")
    remote = enroll_device_agent_over_ssh(host, user, port, public_key_path,
        password=password, identity_file=str(identity) if identity else None)
    enrolled = store.register_device_public_key(state['DEVICE_SERIAL'], state['FINGERPRINT'],
        remote['device_public_key_pem'], actor,
        metadata={'hostname': state.get('HOSTNAME', ''), 'ssh_host': host,
                  'agent_path': remote.get('agent_path'),
                  'key_protection': remote.get('private_key_protection')})
    challenge = store.create_device_challenge(state['DEVICE_SERIAL'], state['FINGERPRINT'], 'ENROLLMENT')
    signed = run_device_agent_over_ssh(host, user, port, 'sign-challenge', challenge,
        password=password, identity_file=str(identity) if identity else None)
    proof = store.verify_device_challenge(challenge, signed['response'])
    return {'remote_agent': remote, 'server_key_registration': enrolled,
            'proof_of_possession': proof}


def _verify_device_license(store, host, user, port, identity, password, state):
    from .ssh import verify_device_authorization_over_ssh
    challenge = store.create_device_challenge(state['DEVICE_SERIAL'], state['FINGERPRINT'], 'AUTHORIZATION')
    result = verify_device_authorization_over_ssh(host, user, port, challenge,
        password=password, identity_file=str(identity) if identity else None)
    if not result.get('verification') or result['verification'].get('result') != 'AUTHORIZATION_VALID':
        raise RuntimeError('设备端授权签名验证未通过：{}'.format(result))
    proof = store.verify_device_challenge(challenge, result['response'])
    authorization = store.mark_authorization_verified(state['DEVICE_SERIAL'], proof['device_key_id'])
    return {'device_license_verification': result['verification'],
            'challenge_response': proof, 'authorization_status': authorization}


def _query_device_authorization(store):
    """Read-only SSH query of device-side and server-side authorization data."""
    from .ssh import run_device_agent_over_ssh

    host = input('设备 SSH 地址：').strip()
    port = int(input('SSH 端口 [22]：').strip() or '22')
    user = input('SSH 用户 [root]：').strip() or 'root'
    auth = input('认证方式 [1=密码, 2=私钥]：').strip() or '1'
    identity = None; password = None
    if auth == '1':
        password = getpass.getpass('SSH 密码（不会保存）：')
    elif auth == '2':
        identity_text = input('私钥文件路径 [留空自动使用当前用户 ~/.ssh 默认密钥、SSH Agent 和 SSH 配置]：').strip()
        identity = Path(identity_text).expanduser() if identity_text else None
    else:
        raise ValueError('无效认证方式')

    print('正在通过 SSH 自动读取设备身份和授权文件（只读）……')
    state = fetch_device_over_ssh(host, user, port, identity, password=password)
    server_check = store.preflight_device(state)

    local_authorization = {'file_status': 'NOT_FOUND'}
    raw = state.get('AUTHORIZATION_RAW') or ''
    if raw:
        try:
            document = json.loads(raw)
            payload = document.get('payload') if isinstance(document, dict) else None
            if not isinstance(payload, dict):
                raise ValueError('授权文件缺少有效 payload')
            local_authorization = {
                'file_status': 'PRESENT',
                'schema': payload.get('schema'),
                'license_id': payload.get('license_id'),
                'serial': payload.get('serial'),
                'fingerprint': payload.get('fingerprint'),
                'issued_at': payload.get('issued_at'),
                'expires_at': payload.get('expires_at'),
                'authorization_status': payload.get('authorization_status'),
                'key_id': payload.get('key_id'),
                'signature_algorithm': payload.get('signature_algorithm'),
            }
        except (TypeError, ValueError) as exc:
            local_authorization = {'file_status': 'INVALID_JSON_OR_FORMAT', 'error': str(exc)}

    device_verification = {'result': 'NOT_CHECKED'}
    if local_authorization.get('file_status') == 'PRESENT':
        try:
            device_verification = run_device_agent_over_ssh(
                host, user, port, 'verify', password=password,
                identity_file=str(identity) if identity else None)
        except Exception as exc:
            device_verification = {'result': 'VERIFICATION_UNAVAILABLE_OR_FAILED',
                                   'error': str(exc)}

    try:
        production = store.show_production_device(state.get('DEVICE_SERIAL', ''))
    except KeyError:
        production = {'status': 'NOT_REGISTERED'}
    _show({
        'query_mode': 'READ_ONLY',
        'device_identity': {
            'device_serial': state.get('DEVICE_SERIAL'),
            'fingerprint': state.get('FINGERPRINT'),
            'hostname': state.get('HOSTNAME'),
            'identity_source': state.get('IDENTITY_SOURCE'),
        },
        'device_local_authorization': local_authorization,
        'device_signature_verification': device_verification,
        'server_authorization_cross_check': server_check,
        'server_production_record': production,
    })


def _authorized_management_connection(store, purpose):
    """Collect SSH details and require a fresh server/device authorization proof."""
    host = input('设备 SSH 地址：').strip()
    port = int(input('SSH 端口 [22]：').strip() or '22')
    user = input('SSH 用户 [root]：').strip() or 'root'
    auth = input('认证方式 [1=密码, 2=私钥]：').strip() or '1'
    identity = None; password = None
    if auth == '1':
        password = getpass.getpass('SSH 密码（不会保存）：')
    elif auth == '2':
        identity_text = input('私钥文件路径 [留空自动使用当前用户 ~/.ssh 默认密钥、SSH Agent 和 SSH 配置]：').strip()
        identity = Path(identity_text).expanduser() if identity_text else None
    else:
        raise ValueError('无效认证方式')
    print('第一步：SSH 设备身份只读预检……')
    state = fetch_device_over_ssh(host, user, port, identity, password=password)
    preflight = store.preflight_device(state)
    if preflight.get('status') != 'AUTHORIZED':
        _show({'device_serial': state.get('DEVICE_SERIAL'),
               'fingerprint': state.get('FINGERPRINT'), 'server_cross_check': preflight})
        raise ValueError('设备未处于服务端 AUTHORIZED 状态，拒绝执行设备管理操作')
    production = store.show_production_device(state['DEVICE_SERIAL'])
    if production.get('fingerprint') != state.get('FINGERPRINT'):
        raise ValueError('设备 Fingerprint 与生产记录不一致，拒绝远程管理')
    print('第二步：执行设备端 Ed25519 授权验签和在线挑战应答……')
    proof = _verify_device_license(store, host, user, port, identity, password, state)
    if proof.get('authorization_status', {}).get('result') != 'DEVICE_AUTHORIZATION_VERIFIED':
        raise ValueError('设备端授权验证未完成，拒绝执行远程管理')
    print('{}：设备身份、授权签名及私钥持有证明均已通过。'.format(purpose))
    return host, user, port, identity, password, state, production, proof


def _load_software_catalog(store=None):
    """Load the administrator-managed software allowlist; package defaults are read-only fallback."""
    path = store.config_dir / 'software_catalog.json' if store is not None else None
    if path is not None and path.is_file():
        raw = json.loads(path.read_text(encoding='utf-8'))
    else:
        default_path = Path(__file__).with_name('software_catalog.json')
        raw = json.loads(default_path.read_text(encoding='utf-8'))
    if not isinstance(raw, dict) or not isinstance(raw.get('software_catalog'), list):
        raise ValueError('software_catalog.json 格式错误：必须包含 software_catalog 数组')
    catalog = []
    seen = set()
    managers = {'apt', 'dnf', 'yum', 'zypper', 'apk'}
    for item in raw['software_catalog']:
        if not isinstance(item, dict):
            raise ValueError('软件清单条目必须是 JSON 对象')
        software_id = item.get('id')
        if not isinstance(software_id, str) or not re.fullmatch(r'[a-zA-Z0-9_.+-]{1,64}', software_id):
            raise ValueError('软件清单存在无效 id')
        if software_id in seen:
            raise ValueError('软件清单存在重复 id：' + software_id)
        seen.add(software_id)
        if not isinstance(item.get('enabled', True), bool):
            raise ValueError('软件 enabled 必须是布尔值：' + software_id)
        packages = item.get('packages')
        if not isinstance(packages, dict) or not packages or any(
                manager not in managers or not isinstance(package, str) or not package.strip()
                for manager, package in packages.items()):
            raise ValueError('软件 packages 配置无效：' + software_id)
        binaries = item.get('binaries', {'default': [software_id]})
        if not isinstance(binaries, (dict, list)):
            raise ValueError('软件 binaries 配置无效：' + software_id)
        services = item.get('services', {})
        if not isinstance(services, dict) or any(
                manager not in managers or not isinstance(service, str) or not service.strip()
                for manager, service in services.items()):
            raise ValueError('软件 services 配置无效：' + software_id)
        blocked = item.get('uninstall_blocked_managers', [])
        if not isinstance(blocked, list) or any(manager not in managers for manager in blocked):
            raise ValueError('软件 uninstall_blocked_managers 配置无效：' + software_id)
        if not isinstance(item.get('uninstall_supported', True), bool):
            raise ValueError('软件 uninstall_supported 必须是布尔值：' + software_id)
        normalized = dict(item)
        normalized['enabled'] = item.get('enabled', True)
        normalized['name'] = item.get('name') or software_id
        normalized['binaries'] = binaries
        normalized['services'] = services
        normalized['uninstall_blocked_managers'] = blocked
        normalized['uninstall_supported'] = item.get('uninstall_supported', True)
        if normalized['enabled']:
            catalog.append(normalized)
    if not catalog:
        raise ValueError('软件允许清单为空：至少启用一个软件')
    return catalog


def _parse_software_selection(raw, catalog=None):
    catalog = catalog if catalog is not None else _load_software_catalog()
    values = [item.strip() for item in raw.split(',') if item.strip()]
    by_number = {str(index): item['id'] for index, item in enumerate(catalog, 1)}
    if not values or any(item not in by_number for item in values):
        raise ValueError('请输入 1～{} 的有效编号，可用逗号选择多个，例如 1,2'.format(len(catalog)))
    result = []
    for item in values:
        software_id = by_number[item]
        if software_id not in result:
            result.append(software_id)
    return result

def _load_defaults(store):
    path = store.config_dir / 'registration_defaults.json'
    try:
        data = json.loads(path.read_text(encoding='utf-8'))
        return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}


def _save_defaults(store, data):
    path = store.config_dir / 'registration_defaults.json'
    atomic_write(path, (json.dumps(data, ensure_ascii=False, indent=2) + '\n').encode('utf-8'), 0o600)


def _ask_value(label, default=None, allow_empty=True):
    suffix = ' [{}]'.format(default) if default not in (None, '') else ''
    while True:
        value = input(label + suffix + '：').strip()
        if not value and default not in (None, ''):
            return str(default)
        if not value and allow_empty:
            return None
        if not value:
            print('此项不能为空，请重新输入。')
            continue
        return value


def _ask_region_and_number(store, defaults, state):
    mode_default = defaults.get('region_code_mode', 'ISO')
    mode_default_num = '2' if mode_default == 'CUSTOM' else '1'
    while True:
        mode = input('区域码模式 [1=ISO官方代码, 2=自定义两位代码] [{}]：'.format(mode_default_num)).strip() or mode_default_num
        if mode in ('1', '2'):
            break
        print('输入错误：只能选择 1 或 2。')
    mode_name = 'ISO' if mode == '1' else 'CUSTOM'
    code_default = defaults.get('region_code', '')
    while True:
        code = _ask_value('国家/地区两位代码', code_default, allow_empty=False).upper()
        if not re.fullmatch(r'[A-Z]{2}', code):
            print('区域码必须是两位英文字母，请重新输入。')
            continue
        if mode_name == 'ISO' and code not in COUNTRY_MAP:
            print('该代码不是 ISO 3166-1 alpha-2 官方代码，请重新输入或选择自定义模式。')
            continue
        break

    last_num = defaults.get('last_device_number')
    try:
        suggested_num = int(last_num) + 1 if last_num is not None else None
    except (TypeError, ValueError):
        suggested_num = None
    if suggested_num is not None and suggested_num > 254:
        suggested_num = None
    while True:
        raw = _ask_value('全球设备编号（1～254）', suggested_num, allow_empty=False)
        if not re.fullmatch(r'[0-9]{1,3}', raw or ''):
            print('设备编号必须为 1～254 的整数。')
            continue
        number = int(raw)
        if not 1 <= number <= 254:
            print('设备编号超出范围，请重新输入。')
            continue
        hostname = '{}-{}'.format(code, number)
        ip = parse_hostname_ip(hostname, allow_custom_country=(mode_name == 'CUSTOM'))
        conflicts = store.check_registration_conflicts(state['DEVICE_SERIAL'].upper(), hostname, ip)
        interface_ips = [x.strip() for x in str(state.get('N2N_INTERFACE_IPS', '')).split(',') if x.strip()]
        if ip in interface_ips and state.get('EDGE_CONFIG_IP') != ip:
            conflicts.append('设备网络接口已存在目标 N2N IP，但 edge.conf 当前配置不一致')
        if conflicts:
            print('发现冲突：')
            for item in conflicts:
                print('  - ' + item)
            print('请重新输入设备编号。')
            continue
        return mode_name, code, number, hostname, ip


def _ask_barcode(store, defaults):
    suggested = None
    last = defaults.get('last_barcode')
    try:
        if last is not None and int(last) < 9999999999:
            candidate = int(last) + 1
            while candidate <= 9999999999:
                value = '{:010d}'.format(candidate)
                with store.connect() as con:
                    exists = con.execute('SELECT 1 FROM barcode_registry WHERE barcode=?', (value,)).fetchone()
                if not exists:
                    suggested = value
                    break
                candidate += 1
    except (TypeError, ValueError):
        pass
    if suggested is None:
        suggested = store.next_barcode_candidate()
    while True:
        value = input('条形码（回车使用上次成功编号+1；输入 AUTO 自动分配）[{}]：'.format(suggested)).strip().upper()
        if not value:
            return suggested
        if value == 'AUTO':
            return None
        if not re.fullmatch(r'[0-9]{10}', value):
            print('条形码必须严格为 10 位数字，当前为 {} 位；请重新输入。'.format(len(value)))
            continue
        with store.connect() as con:
            row = con.execute('SELECT serial FROM barcode_registry WHERE barcode=?', (value,)).fetchone()
        if row:
            print('条形码已分配给设备 {}，请重新输入。'.format(row['serial']))
            continue
        return value


def _ask_product_fields(store, defaults):
    fields = {}
    prompts = (
        ('manufacturer', '制造商名称'),
        ('product_model', '产品型号'),
        ('product_series', '产品系列'),
        ('material_code', '物料代码'),
    )
    for key, label in prompts:
        fields[key] = _ask_value(label + '（可留空）', defaults.get(key), allow_empty=True)
    # Production date defaults to today, never to the previous registration.
    date_default = date.today().isoformat()
    while True:
        raw = input('生产日期 YYYY-MM-DD [默认 {}；输入 NONE 留空]：'.format(date_default)).strip()
        value = None if raw.upper() == 'NONE' else (raw or date_default)
        try:
            store._validate_product_fields(fields['manufacturer'], fields['product_model'],
                                           fields['product_series'], fields['material_code'], value)
            fields['production_date'] = value
            return fields
        except ValueError as exc:
            print('生产日期错误：{}。请重新输入。'.format(exc))


def run_menu(root: Path):
    store = LicenseStore(root)
    actor = os.environ.get('SUDO_USER') or os.environ.get('USER') or 'unknown'
    while True:
        print('\n' + '=' * 58)
        print(' 设备注册与生产管理系统 2.4.0 Preview 13')
        print('=' * 58)
        print('  1. 新设备注册 / 授权撤销（SSH）')
        print('  2. 已注册生产设备列表')
        print('  3. 查看设备详情')
        print('  4. 已授权设备列表')
        print('  5. 审计记录完整性检查')
        print('  6. 生成服务器 Ed25519 密钥')
        print('  7. 被管理设备初始化（时区 / 启动目标 / N2N IP / 授权查询）')
        print('  8. 被授权客户端软件管理')
        print('  9. 查看 Web 查询服务配置说明')
        print('  0. 退出')
        choice = input('请选择：').strip()
        try:
            if choice == '0':
                return 0
            if choice == '1':
                action = input('请选择 [1=新设备注册, 2=授权撤销, 3=已撤销设备重新授权, 4=设备密钥初始化/登记, 5=首次授权签发/验证, 0=返回主菜单]：').strip()
                if action == '0':
                    continue
                if action not in ('1', '2', '3', '4', '5'):
                    print('无效选项'); continue
                host = input('设备 SSH 地址：').strip()
                port = int(input('SSH 端口 [22]：').strip() or '22')
                user = input('SSH 用户 [root]：').strip() or 'root'
                auth = input('认证方式 [1=密码, 2=私钥]：').strip() or '1'
                identity = None
                password = None
                if auth == '1':
                    password = getpass.getpass('SSH 密码（不会保存）：')
                elif auth == '2':
                    identity_text = input('私钥文件路径 [留空自动使用当前用户 ~/.ssh 默认密钥、SSH Agent 和 SSH 配置]：').strip()
                    identity = Path(identity_text).expanduser() if identity_text else None
                else:
                    print('无效认证方式'); continue

                # Step 1: SSH and read-only identity/authorization/N2N preflight.
                print('第一步：SSH 设备身份、授权和 N2N 预检（只读，不修改设备）……')
                state = fetch_device_over_ssh(host, user, port, identity, password=password)
                preflight = store.preflight_device(state)
                # Only repair /etc/hosts after the server has accepted the observed
                # identity; identity conflicts must never trigger remote writes.
                if preflight.get('status') not in ('IDENTITY_INVALID', 'IDENTITY_CONFLICT', 'IDENTITY_MISMATCH'):
                    print('第二步：检查并自动补全设备 /etc/hosts（仅缺失时备份后追加，不修改 /etc/hostname）……')
                    try:
                        from .ssh import ensure_hosts_entry_over_ssh
                        hosts_result = ensure_hosts_entry_over_ssh(host, user, port,
                            password=password, identity_file=str(identity) if identity else None)
                        if hosts_result.get('result') == 'HOSTS_ENTRY_ADDED':
                            print('已自动补全 /etc/hosts：{}（备份：{}）'.format(
                                hosts_result.get('hostname'), hosts_result.get('backup')))
                        elif hosts_result.get('result') == 'HOSTS_ENTRY_PRESENT':
                            print('/etc/hosts 已包含当前主机名映射，无需修改。')
                        else:
                            print('/etc/hosts 自动检查未修改设备：{}'.format(hosts_result))
                    except Exception as hosts_error:
                        print('警告：自动补全 /etc/hosts 失败，不影响本次身份预检结果：{}'.format(hosts_error))
                else:
                    print('服务端身份核验未通过，跳过 /etc/hosts 自动修改。')
                if action == '5':
                    if preflight.get('status') != 'REGISTERED_PENDING_AUTH_VERIFICATION':
                        print('首次授权仅适用于已注册、身份匹配且尚未授权的设备；当前状态为 {}。'.format(
                            preflight.get('status')))
                        print('已撤销设备请使用菜单 1 → 3；已授权设备无需重复签发。')
                        continue
                    device_key = store.get_device_public_key(state['DEVICE_SERIAL'])
                    if (not device_key or device_key.get('status') != 'ACTIVE' or
                            device_key.get('fingerprint') != state.get('FINGERPRINT')):
                        print('设备密钥尚未登记或与当前 Fingerprint 不匹配。请先单独执行菜单 1 → 4。')
                        continue
                    _show({'device_serial': state.get('DEVICE_SERIAL'),
                           'fingerprint': state.get('FINGERPRINT'),
                           'hostname': state.get('HOSTNAME'),
                           'server_status': preflight.get('status'),
                           'device_key_id': device_key.get('public_key_id'),
                           'operation': 'INITIAL_AUTHORIZATION_ONLY'})
                    if input('确认首次签发授权？将复用已登记设备密钥，签发并写入授权 JSON，再执行设备验签和挑战应答。[y/N]：').strip().lower() not in ('y', 'yes'):
                        print('已取消；未签发或交付授权。')
                        continue
                    serial = str(state.get('DEVICE_SERIAL', '')).upper()
                    issued = None
                    remote_result = None
                    delivery = None
                    try:
                        issued = store.issue_initial_authorization(serial, state['FINGERPRINT'], actor)
                        from .ssh import install_device_authorization
                        remote_result = install_device_authorization(host, user, port,
                            issued['license'], password=password,
                            identity_file=str(identity) if identity else None)
                        delivery = store.mark_authorization_delivered(serial)
                        verification = _verify_device_license(store, host, user, port, identity,
                            password, state)
                    except Exception as auth_error:
                        print('首次授权流程尚未全部完成：{}'.format(auth_error))
                        print('可重新进入菜单 1 → 5 重试；已签发授权会复用，不会重新生成设备密钥。')
                        _show({'server_status': 'INITIAL_AUTHORIZATION_PENDING',
                               'server_authorization': locals().get('issued'),
                               'device_installation': locals().get('remote_result', 'NOT_COMPLETED'),
                               'delivery': locals().get('delivery'),
                               'device_verification': 'PENDING'})
                    else:
                        _show({'server_authorization': issued,
                               'device_installation': remote_result,
                               'delivery': delivery,
                               'device_verification': verification})
                    continue
                if action == '4':
                    allowed_key_enrollment = ('PRODUCTION_RECORD_ONLY', 'SERVER_DEVICE_RECORD_ONLY',
                        'REGISTERED_PENDING_AUTH_VERIFICATION', 'REAUTHORIZED_PENDING_DEVICE_VERIFICATION', 'AUTHORIZED')
                    if preflight.get('status') not in allowed_key_enrollment:
                        print('设备必须已有匹配的生产记录，且不能处于撤销/身份冲突状态；拒绝登记设备密钥。')
                        continue
                    if input('确认通过 SSH 初始化/登记设备 Ed25519 密钥？设备将新增 root-only 私钥和独立验证程序。[y/N]：').strip().lower() not in ('y', 'yes'):
                        print('已取消；未初始化设备密钥。')
                        continue
                    try:
                        enrollment = _enroll_and_prove_device_key(store, host, user, port, identity,
                            password, state, actor)
                    except Exception as enroll_error:
                        print('设备密钥初始化/登记未完成：{}'.format(enroll_error))
                        print('若设备端密钥已生成，重新执行本菜单会复用原密钥；不会自动替换。')
                    else:
                        _show({'device_key_enrollment': enrollment})
                    continue
                if action == '3':
                    if preflight.get('status') not in ('AUTHORIZATION_REVOKED', 'REAUTHORIZED_PENDING_DEVICE_VERIFICATION'):
                        print('该设备没有可重新授权的匹配撤销记录，或设备身份核验未通过；拒绝重新授权。')
                        continue
                    serial = str(state.get('DEVICE_SERIAL', '')).upper()
                    _show({'serial': serial, 'hostname': state.get('HOSTNAME'),
                           'fingerprint': state.get('FINGERPRINT'),
                           'server_status': preflight.get('status'),
                           'revoked_at': preflight.get('revoked_at'),
                           'existing_license_id': preflight.get('license_id')})
                    if preflight.get('status') == 'REAUTHORIZED_PENDING_DEVICE_VERIFICATION':
                        confirm_text = '确认重新交付已有授权？将校验/复用设备密钥，执行设备端验签和挑战应答，不重复签发。'
                    else:
                        confirm_text = '确认重新授权？系统将初始化/复用设备 Ed25519 私钥、登记公钥、签发并写入新授权 JSON，随后执行设备端验签和挑战应答。'
                    if input(confirm_text + '[y/N]：').strip().lower() not in ('y', 'yes'):
                        print('已取消；设备及服务端授权状态未改变。')
                        continue
                    try:
                        enrollment = _enroll_and_prove_device_key(store, host, user, port, identity,
                            password, state, actor)
                        issued = store.issue_reauthorization(serial, state['FINGERPRINT'], actor)
                        from .ssh import install_device_authorization
                        remote_result = install_device_authorization(host, user, port,
                            issued['license'], password=password,
                            identity_file=str(identity) if identity else None)
                        delivery = store.mark_authorization_delivered(serial)
                        verification = _verify_device_license(store, host, user, port, identity,
                            password, state)
                    except Exception as remote_error:
                        print('重新授权流程尚未全部完成：{}'.format(remote_error))
                        print('可重新进入菜单 1 → 3 重试；设备密钥和已签发授权会复用，不会自动替换设备密钥。')
                        _show({'server_status': 'REAUTHORIZATION_PENDING',
                               'device_key_enrollment': locals().get('enrollment'),
                               'server_authorization': locals().get('issued'),
                               'device_installation': locals().get('remote_result', 'NOT_COMPLETED'),
                               'delivery': locals().get('delivery'),
                               'device_verification': 'PENDING'})
                    else:
                        _show({'device_key_enrollment': enrollment,
                               'server_authorization': issued, 'device_installation': remote_result,
                               'delivery': delivery, 'device_verification': verification})
                    continue
                if action == '2':
                    if preflight.get('registration') not in ('ALREADY_REGISTERED', 'BLOCKED') or preflight.get('status') in ('IDENTITY_INVALID', 'IDENTITY_CONFLICT', 'IDENTITY_MISMATCH'):
                        print('该设备未能通过服务端身份核对，拒绝撤销。')
                        continue
                    already_revoked = preflight.get('status') == 'AUTHORIZATION_REVOKED'
                    if preflight.get('status') == 'SERVER_DEVICE_DISABLED' or (preflight.get('authorization') == 'REVOKED' and not already_revoked):
                        print('该设备已处于禁用状态，当前记录不是可重试的授权撤销归档。')
                        continue
                    serial = str(state.get('DEVICE_SERIAL', '')).upper()
                    print('即将撤销设备授权：' if not already_revoked else '服务端已撤销该设备，准备保留原授权 JSON 并补写设备端撤销凭据：')
                    _show({'serial': serial, 'hostname': state.get('HOSTNAME'),
                           'fingerprint': state.get('FINGERPRINT'),
                           'server_status': preflight.get('status'),
                           'authorization_file': state.get('AUTHORIZATION_STATUS')})
                    revocation_reason = ''
                    if already_revoked:
                        if input('服务端撤销记录已存在；本次仅补写设备端撤销凭据，保留原授权 JSON，不会重复写入撤销记录。继续？[y/N]：').strip().lower() not in ('y', 'yes'):
                            print('已取消；服务端撤销状态保持不变。')
                            continue
                        revoked = {'result': 'ALREADY_REVOKED', 'serial': serial,
                                   'revoked_at': preflight.get('revoked_at'),
                                   'record': None, 'record_error': None}
                    else:
                        reason = input('撤销原因（可留空）：').strip() or '管理员通过 SSH 菜单执行撤销'
                        revocation_reason = reason
                        if input('确认撤销该设备授权？此操作会写入服务端撤销记录。[y/N]：').strip().lower() not in ('y', 'yes'):
                            print('已取消；未执行撤销。')
                            continue
                        revoked = store.revoke_authorization(serial, state['FINGERPRINT'], actor, reason, host)
                    try:
                        from .ssh import archive_device_authorization
                        remote_result = archive_device_authorization(host, user, port,
                            password=password, identity_file=str(identity) if identity else None,
                            revocation_record={'serial': serial, 'fingerprint': state['FINGERPRINT'],
                                'hostname': state.get('HOSTNAME', ''),
                                'revoked_at': revoked.get('revoked_at'),
                                'actor': actor, 'reason': revocation_reason or revoked.get('reason', ''),
                                'server_record': revoked.get('record')})
                    except Exception as remote_error:
                        print('服务端撤销已生效，但设备端撤销凭据写入失败：{}'.format(remote_error))
                        print('设备可能离线或 SSH 权限不足；请恢复连接后重新执行撤销凭据写入。')
                        _show({'server_revocation': revoked, 'device_archive': 'FAILED'})
                    else:
                        store.update_revocation_archive(serial, remote_result.get('revocation_record_path'))
                        _show({'server_revocation': revoked, 'device_archive': remote_result})
                    continue
                report = {
                    'identity_source': state.get('IDENTITY_SOURCE'),
                    'device_serial': state.get('DEVICE_SERIAL'),
                    'fingerprint': state.get('FINGERPRINT'),
                    'hostname': state.get('HOSTNAME'),
                    'architecture': state.get('ARCH'),
                    'os_release': state.get('OS_RELEASE'),
                    'authorization_file': state.get('AUTHORIZATION_STATUS'),
                    'n2n_installed': state.get('N2N_INSTALLED'),
                    'n2n_binary': state.get('N2N_BINARY'),
                    'n2n_service': state.get('N2N_SERVICE'),
                    'edge_conf': state.get('EDGE_CONF_PATH'),
                    'edge_config_ip': state.get('EDGE_CONFIG_IP'),
                    'n2n_interface_ips': state.get('N2N_INTERFACE_IPS'),
                    'server_cross_check': preflight,
                }
                print('设备预检报告：')
                _show(report)

                if preflight.get('registration') == 'ALREADY_REGISTERED':
                    print('服务端已存在该设备记录。')
                    keep = input('是否保留设备现有 hostname、N2N 配置及数据库记录？[Y/n]：').strip().lower()
                    if keep in ('', 'y', 'yes'):
                        print('已保留现有信息；未修改设备，也未重复注册。')
                        continue
                    print('当前基线尚不能完成 Ed25519 授权与设备密钥挑战应答验证。为防止未授权修改，拒绝变更已登记设备。')
                    continue
                if preflight.get('registration') != 'NEW_DEVICE_CANDIDATE':
                    print('设备身份或服务端记录存在异常，禁止继续注册/配置。')
                    continue
                if input('该设备尚未在服务端注册。是否按“新设备/未授权设备”流程继续？[y/N]：').strip().lower() != 'y':
                    print('已停止；未修改设备，也未写入注册记录。'); continue

                # N2N must be detected before offering edge.conf management.
                if not state.get('N2N_INSTALLED'):
                    print('未检测到 N2N edge 程序或 edge.conf。')
                    print('本次不提供 edge.conf 配置选项，也不写入生产设备记录；请先完成 N2N 安装后重新预检。')
                    continue
                edge_conf = state.get('EDGE_CONF_PATH') or ''
                if not edge_conf or edge_conf == 'NOT_FOUND':
                    print('检测到 N2N 程序，但没有找到可读取的 edge.conf。')
                    print('为避免创建或覆盖未知配置，本次停止；请先确认设备 N2N 配置文件路径。')
                    continue
                current_hostname = (state.get('HOSTNAME') or '').strip().upper()
                current_edge_ip = (state.get('EDGE_CONFIG_IP') or '').strip()
                current_match = False
                current_mode = None
                defaults = _load_defaults(store)
                if re.fullmatch(r'[A-Z]{2}-[0-9]{1,3}', current_hostname):
                    prefix = current_hostname.split('-', 1)[0]
                    current_mode = defaults.get('region_code_mode') if defaults.get('region_code') == prefix else None
                    if current_mode not in ('ISO', 'CUSTOM'):
                        current_mode = 'ISO' if prefix in COUNTRY_MAP else 'CUSTOM'
                    try:
                        expected = parse_hostname_ip(current_hostname, allow_custom_country=(current_mode == 'CUSTOM'))
                        current_match = current_edge_ip == expected
                    except ValueError:
                        current_match = False
                preserve = False
                if current_match:
                    print('检测到现有生产配置：{} / {}'.format(current_hostname, current_edge_ip))
                    preserve = input('是否保留设备现有 hostname 和 edge.conf？[Y/n]：').strip().lower() in ('', 'y', 'yes')
                elif current_hostname:
                    print('当前 hostname/N2N 配置尚未形成有效匹配：hostname={}，edge.conf -a={}'.format(current_hostname, current_edge_ip or '未设置'))
                    if current_hostname in ('TEAMHD', 'TEAMHD.LOCAL'):
                        print('检测到默认初始 hostname teamhd。')

                if preserve:
                    prefix = current_hostname.split('-', 1)[0]
                    mode_default = '2' if current_mode == 'CUSTOM' else '1'
                    while True:
                        mode_choice = input('现有区域码 {} 的模式 [1=ISO官方代码, 2=自定义两位代码] [{}]：'.format(prefix, mode_default)).strip() or mode_default
                        if mode_choice not in ('1', '2'):
                            print('输入错误：只能选择 1 或 2。')
                            continue
                        region_mode = 'ISO' if mode_choice == '1' else 'CUSTOM'
                        if region_mode == 'ISO' and prefix not in COUNTRY_MAP:
                            print('该区域码不是 ISO 官方代码，请选择自定义模式。')
                            continue
                        break
                    country_code = prefix
                    number = int(current_hostname.rsplit('-', 1)[1])
                    new_hostname = current_hostname
                    n2n_ip = current_edge_ip
                    configure = False
                    conflicts = store.check_registration_conflicts(state['DEVICE_SERIAL'].upper(), new_hostname, n2n_ip)
                    if conflicts:
                        print('现有配置与服务端数据库冲突：')
                        for item in conflicts: print('  - ' + item)
                        print('停止操作；不会覆盖现有记录。'); continue
                else:
                    configure = input('是否由服务端设置生产 hostname 和 edge.conf？[y/N]：').strip().lower() == 'y'
                    if not configure:
                        print('未选择服务端配置，且当前设备配置不能直接作为有效生产配置；本次停止。')
                        continue
                    region_mode, country_code, number, new_hostname, n2n_ip = _ask_region_and_number(store, defaults, state)

                barcode = _ask_barcode(store, defaults)
                fields = _ask_product_fields(store, defaults)
                # Final read-only conflict check before confirmation; DB constraints remain authoritative.
                conflicts = store.check_registration_conflicts(state['DEVICE_SERIAL'].upper(), new_hostname, n2n_ip, barcode)
                if conflicts:
                    print('最终预检发现冲突，未执行任何远程修改：')
                    for item in conflicts: print('  - ' + item)
                    continue
                print('\n========== 注册信息确认 ==========')
                _show({
                    'device_serial': state.get('DEVICE_SERIAL'),
                    'hostname': new_hostname,
                    'region_code_mode': region_mode,
                    'region_code': country_code,
                    'device_number': number,
                    'n2n_ip': n2n_ip,
                    'n2n_installed': state.get('N2N_INSTALLED'),
                    'edge_conf': edge_conf,
                    'barcode': barcode or '自动分配：' + store.next_barcode_candidate(),
                    'manufacturer': fields['manufacturer'],
                    'product_model': fields['product_model'],
                    'product_series': fields['product_series'],
                    'material_code': fields['material_code'],
                    'production_date': fields['production_date'],
                })
                if input('确认执行设备配置并写入数据库？[y/N]：').strip().lower() not in ('y', 'yes'):
                    print('已取消；未修改设备配置，也未写入注册记录。'); continue

                config_result = None
                if configure:
                    from .remote import configure_device
                    config_result = configure_device(host, user, port, new_hostname,
                        password=password, identity_file=str(identity) if identity else None,
                        edge_conf=edge_conf, allow_custom_country=(region_mode == 'CUSTOM'))
                state['HOSTNAME'] = new_hostname
                state['N2N_IP'] = n2n_ip
                try:
                    result = store.register_ssh_device(state, host, user, port,
                        str(identity) if identity else None, actor, barcode,
                        fields['manufacturer'], fields['product_model'], fields['production_date'],
                        fields['product_series'], fields['material_code'],
                        allow_custom_country=(region_mode == 'CUSTOM'), region_code_mode=region_mode)
                except Exception as registration_error:
                    # A post-commit registration snapshot failure can raise after the DB row exists.
                    # Only compensate the device when the authoritative DB row was not committed.
                    committed = False
                    try:
                        saved = store.show_production_device(state['DEVICE_SERIAL'])
                        committed = (saved.get('hostname') == new_hostname and saved.get('n2n_ip') == n2n_ip)
                    except Exception:
                        committed = False
                    if config_result and not committed:
                        try:
                            from .remote import restore_device_configuration
                            rollback_result = restore_device_configuration(
                                host, user, port, config_result['backup'],
                                config_result['previous_hostname'], edge_conf,
                                password=password, identity_file=str(identity) if identity else None)
                            print('数据库注册失败，设备配置已自动回滚：')
                            _show(rollback_result)
                        except Exception as rollback_error:
                            print('严重：数据库注册失败，且设备自动回滚失败。')
                            print('请保留以下备份并人工恢复：{}'.format(config_result.get('backup')))
                            print('回滚错误：{}'.format(rollback_error))
                    raise registration_error
                if config_result:
                    print('设备配置完成：')
                    _show(config_result)
                _show(result)
                # Defaults advance only after successful DB registration.
                defaults.update({
                    'region_code_mode': region_mode,
                    'region_code': country_code,
                    'last_device_number': number,
                    'last_barcode': result['barcode'],
                    'manufacturer': fields['manufacturer'],
                    'product_model': fields['product_model'],
                    'product_series': fields['product_series'],
                    'material_code': fields['material_code'],
                    'production_date': fields['production_date'],
                })
                _save_defaults(store, defaults)
            elif choice == '2':
                _show({'devices': store.list_production_devices()})
            elif choice == '3':
                serial = input('设备硬件序列号：').strip()
                _show(store.show_production_device(serial))
            elif choice == '4':
                _show({'devices': store.list_devices()})
            elif choice == '5':
                _show(store.audit_verify())
            elif choice == '6':
                if input('确认生成服务器签名密钥？[y/N]：').strip().lower() == 'y':
                    _show(store.server_keygen())
            elif choice == '7':
                print('被管理设备初始化：时区 / systemd 启动目标 / N2N IP / 授权信息查询')
                operation = input('请选择 [1=设置时区, 2=设置启动目标, 3=校正 N2N IP, 4=组合配置, 5=只查看当前配置, 6=授权信息自动检测, 0=返回主菜单]：').strip()
                if operation == '0':
                    continue
                if operation not in ('1', '2', '3', '4', '5', '6'):
                    print('无效选项'); continue
                if operation == '6':
                    _query_device_authorization(store)
                    continue
                host, user, port, identity, password, state, production, proof = _authorized_management_connection(store, '设备初始化')
                from .remote import inspect_device_management, configure_device_management
                edge_conf = state.get('EDGE_CONF_PATH') or ''
                current = inspect_device_management(host, user, port, edge_conf,
                    password=password, identity_file=str(identity) if identity else None)
                print('设备当前配置：'); _show(current)
                if operation == '5':
                    continue
                target_timezone = None; target_boot = None; target_n2n = None
                if operation in ('1', '4'):
                    raw = input('目标时区（例如 Asia/Tokyo、Asia/Shanghai；留空保持当前值 {}）：'.format(current.get('timezone', '未知'))).strip()
                    target_timezone = raw or None
                if operation in ('2', '4'):
                    print('可用启动目标：{}'.format(', '.join(current.get('available_targets') or [])))
                    raw = input('目标 systemd 启动目标（例如 multi-user.target；留空保持当前值 {}）：'.format(current.get('boot_target', '未知'))).strip()
                    target_boot = raw or None
                if operation in ('3', '4'):
                    target_n2n = production.get('n2n_ip')
                    if not target_n2n:
                        raise ValueError('服务端生产记录没有 N2N IP，拒绝使用未登记地址')
                    print('N2N IP 以服务端生产记录为准：{}；不会接受手工输入其他地址。'.format(target_n2n))
                if target_timezone is None and target_boot is None and target_n2n is None:
                    print('没有选择任何变更；设备未修改。'); continue
                _show({'device_serial': state.get('DEVICE_SERIAL'), 'hostname': production.get('hostname'),
                       'timezone': target_timezone, 'boot_target': target_boot,
                       'n2n_ip': target_n2n, 'edge_conf': edge_conf})
                if input('确认执行以上设备配置？时区和启动目标立即生效；N2N edge 服务不会自动重启。[y/N]：').strip().lower() not in ('y', 'yes'):
                    print('已取消；设备配置未修改。'); continue
                result = configure_device_management(host, user, port, timezone=target_timezone,
                    boot_target=target_boot, n2n_ip=target_n2n, edge_conf=edge_conf,
                    password=password, identity_file=str(identity) if identity else None)
                print('设备配置操作结果：'); _show(result)
                verified = inspect_device_management(host, user, port, edge_conf,
                    password=password, identity_file=str(identity) if identity else None)
                print('配置回读结果：'); _show(verified)
            elif choice == '8':
                print('被授权客户端软件管理（仅管理 DLS 允许清单）')
                operation = input('请选择 [1=只查看状态, 2=安装软件, 3=卸载软件, 0=返回主菜单]：').strip()
                if operation == '0':
                    continue
                if operation not in ('1', '2', '3'):
                    print('无效选项'); continue
                host, user, port, identity, password, state, production, proof = _authorized_management_connection(store, '软件管理')
                from .remote import manage_device_software
                software_catalog = _load_software_catalog(store)
                status = manage_device_software(host, user, port, 'status',
                    password=password, identity_file=str(identity) if identity else None,
                    catalog=software_catalog)
                print('设备软件状态：'); _show(status)
                if operation == '1':
                    continue
                print('软件清单：' + ', '.join('{}={}'.format(index, item['name'])
                    for index, item in enumerate(software_catalog, 1)))
                selected = _parse_software_selection(
                    input('输入要{}的软件编号（逗号分隔）：'.format('安装' if operation == '2' else '卸载')).strip(),
                    software_catalog)
                if operation == '3':
                    blocked = [item['id'] for item in software_catalog
                               if item['id'] in selected and status.get('package_manager') in item.get('uninstall_blocked_managers', [])]
                    if blocked:
                        if blocked == ['arping']:
                            raise ValueError('当前发行版的 arping 由 iputils 共享软件包提供；卸载可能影响 ping，已拒绝该操作')
                        raise ValueError('当前发行版不支持安全卸载这些软件：' + ', '.join(blocked))
                    unsupported = [item['id'] for item in software_catalog
                                   if item['id'] in selected and not item.get('uninstall_supported', True)]
                    if unsupported:
                        raise ValueError('软件清单禁止卸载：' + ', '.join(unsupported))
                _show({'device_serial': state.get('DEVICE_SERIAL'), 'hostname': production.get('hostname'),
                       'action': 'INSTALL' if operation == '2' else 'REMOVE', 'packages': selected,
                       'package_manager': status.get('package_manager')})
                if input('确认执行软件包{}？[y/N]：'.format('安装' if operation == '2' else '卸载')).strip().lower() not in ('y', 'yes'):
                    print('已取消；未执行软件包操作。'); continue
                result = manage_device_software(host, user, port,
                    'install' if operation == '2' else 'remove', selected,
                    password=password, identity_file=str(identity) if identity else None,
                    catalog=software_catalog)
                print('软件管理结果：'); _show(result)
            elif choice == '9':
                print('Web 只读查询：dls web --host 127.0.0.1 --port 8080')
                print('设置 DLS_WEB_USER 和 DLS_WEB_PASSWORD 后启动；建议通过反向代理启用 HTTPS。')
            else:
                print('无效选项')
        except KeyboardInterrupt:
            print('\n已取消当前操作。')
        except Exception as exc:
            print('操作失败：{}'.format(exc))
        input('\n按 Enter 返回主菜单……')
