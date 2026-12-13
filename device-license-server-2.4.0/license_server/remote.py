from __future__ import annotations
import base64
import json
import shlex
from typing import Optional

from .country import validate_hostname


def configure_device(host: str, user: str, port: int, hostname: str,
                    password: Optional[str] = None, identity_file: Optional[str] = None,
                    edge_conf: str = '/etc/n2n/edge.conf', timeout: int = 20,
                    allow_custom_country: bool = False):
    """Set hostname and the existing -a option, preserving all other edge.conf lines."""
    code, number = validate_hostname(hostname, allow_custom=allow_custom_country)
    address = '10.100.10.{}/24'.format(number)
    script = r'''import os,re,sys,json,shutil,tempfile,subprocess,datetime
hostname, address, conf = sys.argv[1:4]
if os.geteuid() != 0: raise SystemExit('必须以 root 权限执行')
if not os.path.isfile(conf): raise SystemExit('配置文件不存在：'+conf)
with open(conf,'r',encoding='utf-8') as f: original=f.read()
lines=original.splitlines(True)
pattern=re.compile(r'^(\s*-a(?:\s+|=))([^\s#]+)(.*)$')
found=0; updated=[]
for line in lines:
    m=pattern.match(line.rstrip('\r\n'))
    if m and not line.lstrip().startswith('#'):
        found+=1
        ending='\r\n' if line.endswith('\r\n') else ('\n' if line.endswith('\n') else '')
        updated.append(m.group(1)+address+m.group(3)+ending)
    else: updated.append(line)
if found != 1: raise SystemExit('edge.conf 中必须且只能存在一条有效 -a 地址配置，当前匹配数：%d'%found)
new=''.join(updated)
stamp=datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%SZ')
backup=conf+'.dls-'+stamp+'.bak'
shutil.copy2(conf,backup)
old=subprocess.check_output(['hostnamectl','--static'],text=True).strip()
try:
    fd,tmp=tempfile.mkstemp(prefix='.edge.conf.dls.',dir=os.path.dirname(conf) or '.')
    with os.fdopen(fd,'w',encoding='utf-8') as f: f.write(new); f.flush(); os.fsync(f.fileno())
    shutil.copystat(conf,tmp); os.replace(tmp,conf)
    subprocess.run(['hostnamectl','set-hostname',hostname],check=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
    actual=subprocess.check_output(['hostnamectl','--static'],text=True).strip()
    with open(conf,'r',encoding='utf-8') as f: verify=f.read()
    if actual != hostname or address not in verify: raise RuntimeError('配置回读验证失败')
except Exception:
    shutil.copy2(backup,conf)
    subprocess.run(['hostnamectl','set-hostname',old],stdout=subprocess.PIPE,stderr=subprocess.PIPE)
    raise
print(json.dumps({'hostname':hostname,'previous_hostname':old,'n2n_ip':address,'backup':backup,'edge_conf':conf},ensure_ascii=False))
'''
    payload = base64.b64encode(script.encode()).decode('ascii')
    python_command = 'python3 -c {} {} {} {}'.format(
        shlex.quote("import base64;exec(base64.b64decode('"+payload+"'))"),
        shlex.quote(hostname), shlex.quote(address), shlex.quote(edge_conf))
    command = 'if [ "$(id -u)" -eq 0 ]; then {}; else sudo -n {}; fi'.format(
        python_command, python_command)
    try:
        import paramiko
    except ImportError as exc:
        raise RuntimeError('远程 hostnamectl/edge.conf 配置需要 Paramiko') from exc
    client = paramiko.SSHClient()
    client.load_system_host_keys()
    try: client.load_host_keys('/etc/ssh/ssh_known_hosts')
    except OSError: pass
    client.set_missing_host_key_policy(paramiko.RejectPolicy())
    try:
        kwargs = {'hostname':host,'port':int(port),'username':user,'timeout':timeout,
                  'banner_timeout':timeout,'auth_timeout':timeout,'allow_agent':password is None,
                  'look_for_keys':password is None}
        if password is not None: kwargs['password']=password
        if identity_file: kwargs['key_filename']=identity_file
        client.connect(**kwargs)
        stdin, stdout, stderr = client.exec_command(command, timeout=timeout)
        out=stdout.read().decode('utf-8','replace'); err=stderr.read().decode('utf-8','replace')
        status=stdout.channel.recv_exit_status()
        if status != 0: raise RuntimeError('远程配置失败：'+(err or out).strip()[:1200])
        try: return json.loads(out.strip().splitlines()[-1])
        except Exception: raise RuntimeError('远程配置返回内容无法解析：'+out[:1000])
    finally:
        client.close()


def restore_device_configuration(host: str, user: str, port: int, backup: str,
                                  previous_hostname: str, edge_conf: str,
                                  password: Optional[str] = None,
                                  identity_file: Optional[str] = None, timeout: int = 20):
    """Compensate a completed remote configuration if the server DB commit fails."""
    script = """import os,sys,json,shutil,subprocess
backup, old_hostname, conf = sys.argv[1:4]
if os.geteuid() != 0: raise SystemExit('必须以 root 权限执行')
if not backup.startswith(conf + '.dls-') or not backup.endswith('.bak'):
    raise SystemExit('拒绝使用非 DLS 备份文件')
if os.path.dirname(os.path.realpath(backup)) != os.path.dirname(os.path.realpath(conf)):
    raise SystemExit('备份文件与配置文件不在同一目录')
if not os.path.isfile(backup) or not os.path.isfile(conf):
    raise SystemExit('备份文件或当前配置文件不存在')
shutil.copy2(backup, conf)
subprocess.run(['hostnamectl','set-hostname',old_hostname],check=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
actual=subprocess.check_output(['hostnamectl','--static'],text=True).strip()
if actual != old_hostname: raise SystemExit('hostname 回滚后验证失败')
print(json.dumps({'result':'REMOTE_CONFIGURATION_ROLLED_BACK','hostname':actual,'edge_conf':conf,'restored_from':backup},ensure_ascii=False))
"""
    payload = base64.b64encode(script.encode()).decode('ascii')
    python_command = 'python3 -c {} {} {} {}'.format(
        shlex.quote("import base64;exec(base64.b64decode('"+payload+"'))"),
        shlex.quote(backup), shlex.quote(previous_hostname), shlex.quote(edge_conf))
    command = 'if [ "$(id -u)" -eq 0 ]; then {}; else sudo -n {}; fi'.format(
        python_command, python_command)
    try:
        import paramiko
    except ImportError as exc:
        raise RuntimeError('远程回滚需要 Paramiko') from exc
    client = paramiko.SSHClient()
    client.load_system_host_keys()
    try: client.load_host_keys('/etc/ssh/ssh_known_hosts')
    except OSError: pass
    client.set_missing_host_key_policy(paramiko.RejectPolicy())
    try:
        kwargs = {'hostname':host,'port':int(port),'username':user,'timeout':timeout,
                  'banner_timeout':timeout,'auth_timeout':timeout,'allow_agent':password is None,
                  'look_for_keys':password is None}
        if password is not None: kwargs['password']=password
        if identity_file: kwargs['key_filename']=identity_file
        client.connect(**kwargs)
        stdin, stdout, stderr = client.exec_command(command, timeout=timeout)
        out=stdout.read().decode('utf-8','replace'); err=stderr.read().decode('utf-8','replace')
        status=stdout.channel.recv_exit_status()
        if status != 0: raise RuntimeError('远程回滚失败：'+(err or out).strip()[:1200])
        try: return json.loads(out.strip().splitlines()[-1])
        except Exception: raise RuntimeError('远程回滚返回内容无法解析：'+out[:1000])
    finally:
        client.close()


def inspect_device_management(host: str, user: str, port: int, edge_conf: str = '',
                              password: Optional[str] = None,
                              identity_file: Optional[str] = None, timeout: int = 30):
    """Read timezone, systemd default target and N2N edge address without changes."""
    from .ssh import _exec_remote_python
    script = r'''import json,os,shutil,subprocess,sys,re
conf='__DLS_EDGE_CONF_B64__'
import base64
conf=base64.b64decode(conf).decode('utf-8')
def run(args):
 try:
  p=subprocess.run(args,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True,timeout=15)
  return p.returncode,p.stdout.strip(),p.stderr.strip()
 except Exception as e: return 127,'',str(e)
manager=next((x for x in ('systemctl','timedatectl') if shutil.which(x)),None)
tz='UNAVAILABLE'; targets=[]; default='UNAVAILABLE'
if shutil.which('timedatectl'):
 rc,out,err=run(['timedatectl','show','--property=Timezone','--value'])
 if rc==0 and out: tz=out
if shutil.which('systemctl'):
 rc,out,err=run(['systemctl','get-default'])
 if rc==0 and out: default=out
 rc,out,err=run(['systemctl','list-unit-files','--type=target','--no-legend','--no-pager'])
 if rc==0:
  targets=sorted(set(line.split()[0] for line in out.splitlines() if line.split() and line.split()[0].endswith('.target')))
edge_ip='NOT_CHECKED'; edge_count=0
if conf and os.path.isfile(conf):
 try:
  with open(conf,'r',encoding='utf-8',errors='replace') as f: lines=f.readlines()
  matches=[]
  for line in lines:
   m=re.match(r'^\s*-a(?:\s+|=)([^\s#]+)',line.rstrip('\r\n'))
   if m and not line.lstrip().startswith('#'): matches.append(m.group(1))
  edge_count=len(matches); edge_ip=matches[0] if len(matches)==1 else ('NOT_FOUND' if not matches else 'AMBIGUOUS')
 except Exception as e: edge_ip='READ_ERROR:'+str(e)
elif conf: edge_ip='CONFIG_NOT_FOUND'
print(json.dumps({'result':'DEVICE_MANAGEMENT_STATUS','timezone':tz,'boot_target':default,
 'available_targets':targets,'edge_conf':conf or None,'n2n_ip':edge_ip,
 'n2n_active_address_count':edge_count,'systemctl_available':bool(shutil.which('systemctl')),
 'timedatectl_available':bool(shutil.which('timedatectl'))},ensure_ascii=False))
'''
    encoded_conf = base64.b64encode((edge_conf or '').encode('utf-8')).decode('ascii')
    script = script.replace('__DLS_EDGE_CONF_B64__', encoded_conf)
    return _exec_remote_python(host, user, port, script, password, identity_file, timeout)


def configure_device_management(host: str, user: str, port: int, *,
                                timezone: Optional[str] = None,
                                boot_target: Optional[str] = None,
                                n2n_ip: Optional[str] = None,
                                edge_conf: str = '',
                                password: Optional[str] = None,
                                identity_file: Optional[str] = None,
                                timeout: int = 60):
    """Apply explicitly selected timezone/default-target/N2N settings with backups and compensation."""
    from .ssh import _exec_remote_python
    import ipaddress
    if timezone is None and boot_target is None and n2n_ip is None:
        raise ValueError('没有选择任何设备配置项目')
    if n2n_ip is not None:
        try:
            address = ipaddress.ip_interface(n2n_ip)
        except ValueError as exc:
            raise ValueError('N2N IP 格式无效') from exc
        if str(address) != n2n_ip or address.version != 4 or address.network.prefixlen != 24 or not str(address.ip).startswith('10.100.10.') or int(str(address.ip).split('.')[-1]) not in range(1,255):
            raise ValueError('N2N IP 必须是服务端分配池中的 10.100.10.1～254/24 地址')
        if not edge_conf:
            raise ValueError('设备预检没有提供可用 edge.conf 路径')
    payload = {'timezone': timezone, 'boot_target': boot_target,
               'n2n_ip': n2n_ip, 'edge_conf': edge_conf}
    encoded = base64.b64encode(json.dumps(payload, ensure_ascii=False).encode('utf-8')).decode('ascii')
    script = r'''import os,sys,json,base64,re,shutil,tempfile,datetime,subprocess,stat
cfg=json.loads(base64.b64decode('__DLS_CONFIG_B64__').decode('utf-8'))
def run(args):
 return subprocess.run(args,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True,timeout=45)
if os.geteuid()!=0: raise SystemExit('必须以 root 权限执行')
old_tz=None; old_target=None; backup=None; old_conf=None; conf=cfg.get('edge_conf') or ''
if cfg.get('timezone'):
 if not shutil.which('timedatectl'): raise SystemExit('设备没有 timedatectl，不能设置时区')
 p=run(['timedatectl','list-timezones'])
 if p.returncode: raise SystemExit('无法读取系统时区列表：'+(p.stderr or p.stdout)[:500])
 if cfg['timezone'] not in p.stdout.splitlines(): raise SystemExit('目标时区不在系统时区数据库中：'+cfg['timezone'])
 p=run(['timedatectl','show','--property=Timezone','--value'])
 if p.returncode: raise SystemExit('无法读取当前时区：'+(p.stderr or p.stdout)[:500])
 old_tz=p.stdout.strip()
if cfg.get('boot_target'):
 if not shutil.which('systemctl'): raise SystemExit('设备没有 systemctl，不能设置启动目标')
 if not re.fullmatch(r'[A-Za-z0-9_.@:-]+\.target',cfg['boot_target']): raise SystemExit('启动目标名称格式无效')
 p=run(['systemctl','list-unit-files','--type=target','--no-legend','--no-pager'])
 if p.returncode: raise SystemExit('无法读取 systemd target 列表：'+(p.stderr or p.stdout)[:500])
 targets={line.split()[0] for line in p.stdout.splitlines() if line.split()}
 if cfg['boot_target'] not in targets: raise SystemExit('目标 systemd target 不存在：'+cfg['boot_target'])
 p=run(['systemctl','get-default'])
 if p.returncode: raise SystemExit('无法读取当前默认启动目标：'+(p.stderr or p.stdout)[:500])
 old_target=p.stdout.strip()
if cfg.get('n2n_ip'):
 if not os.path.isfile(conf): raise SystemExit('N2N edge.conf 不存在：'+conf)
 with open(conf,'r',encoding='utf-8') as f: old_conf=f.read()
 lines=old_conf.splitlines(True); matches=[]
 for i,line in enumerate(lines):
  m=re.match(r'^(\s*-a(?:\s+|=))([^\s#]+)(.*)$',line.rstrip('\r\n'))
  if m and not line.lstrip().startswith('#'): matches.append((i,m,line))
 if len(matches)!=1: raise SystemExit('edge.conf 中必须且只能有一条有效 -a 地址配置，当前匹配数：%d'%len(matches))
 i,m,_=matches[0]; line=lines[i]; ending='\r\n' if line.endswith('\r\n') else ('\n' if line.endswith('\n') else '')
 lines[i]=m.group(1)+cfg['n2n_ip']+m.group(3)+ending
 new_conf=''.join(lines)
 stamp=datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%SZ')
 if new_conf != old_conf:
  backup=conf+'.dls-menu7-'+stamp+'.bak'
  if os.path.exists(backup): raise SystemExit('N2N 配置备份已存在，拒绝覆盖：'+backup)
try:
 if cfg.get('timezone') and cfg['timezone']!=old_tz:
  p=run(['timedatectl','set-timezone',cfg['timezone']])
  if p.returncode: raise RuntimeError('设置时区失败：'+(p.stderr or p.stdout)[:500])
 if cfg.get('boot_target') and cfg['boot_target']!=old_target:
  p=run(['systemctl','set-default',cfg['boot_target']])
  if p.returncode: raise RuntimeError('设置启动目标失败：'+(p.stderr or p.stdout)[:500])
 if cfg.get('n2n_ip') and new_conf != old_conf:
  shutil.copy2(conf,backup); st=os.stat(conf)
  fd,tmp=tempfile.mkstemp(prefix='.edge.conf.dls-menu7.',dir=os.path.dirname(conf) or '.')
  try:
   with os.fdopen(fd,'w',encoding='utf-8') as f: f.write(new_conf); f.flush(); os.fsync(f.fileno())
   os.chmod(tmp,stat.S_IMODE(st.st_mode)); os.chown(tmp,st.st_uid,st.st_gid); os.replace(tmp,conf)
  finally:
   if os.path.exists(tmp): os.unlink(tmp)
 if cfg.get('timezone'):
  p=run(['timedatectl','show','--property=Timezone','--value'])
  if p.returncode or p.stdout.strip()!=cfg['timezone']: raise RuntimeError('时区回读验证失败：'+(p.stderr or p.stdout)[:300])
 if cfg.get('boot_target'):
  p=run(['systemctl','get-default'])
  if p.returncode or p.stdout.strip()!=cfg['boot_target']: raise RuntimeError('默认启动目标回读验证失败：'+(p.stderr or p.stdout)[:300])
 if cfg.get('n2n_ip'):
  with open(conf,'r',encoding='utf-8') as f: verify_lines=f.readlines()
  verify=[]
  for line in verify_lines:
   m=re.match(r'^\s*-a(?:\s+|=)([^\s#]+)',line.rstrip('\r\n'))
   if m and not line.lstrip().startswith('#'): verify.append(m.group(1))
  if verify != [cfg['n2n_ip']]: raise RuntimeError('N2N edge.conf 回读验证失败：'+repr(verify))
except Exception as exc:
 rollback=[]
 if old_conf is not None and backup and os.path.isfile(backup):
  try: shutil.copy2(backup,conf)
  except Exception as e: rollback.append('edge.conf: '+str(e))
 if old_target is not None:
  try:
   p=run(['systemctl','set-default',old_target])
   if p.returncode: rollback.append('boot target: '+(p.stderr or p.stdout)[:300])
  except Exception as e: rollback.append('boot target: '+str(e))
 if old_tz is not None:
  try:
   p=run(['timedatectl','set-timezone',old_tz])
   if p.returncode: rollback.append('timezone: '+(p.stderr or p.stdout)[:300])
  except Exception as e: rollback.append('timezone: '+str(e))
 raise SystemExit('配置失败：{}；回滚结果：{}'.format(exc,rollback or '已恢复原配置'))
print(json.dumps({'result':'DEVICE_MANAGEMENT_CONFIGURED','timezone':cfg.get('timezone'),
 'previous_timezone':old_tz,'boot_target':cfg.get('boot_target'),'previous_boot_target':old_target,
 'n2n_ip':cfg.get('n2n_ip'),'edge_conf':conf or None,'backup':backup,
 'n2n_service_restarted':False},ensure_ascii=False))
'''
    script = script.replace('__DLS_CONFIG_B64__', encoded)
    return _exec_remote_python(host, user, port, script, password, identity_file, timeout)


def manage_device_software(host: str, user: str, port: int, action: str,
                           packages=None, password: Optional[str] = None,
                           identity_file: Optional[str] = None, timeout: int = 900,
                           catalog=None):
    # Inspect/install/remove only software present in the administrator-managed DLS catalog.
    from pathlib import Path
    from .ssh import _exec_remote_python
    if action not in ('status', 'install', 'remove'):
        raise ValueError('软件管理动作无效')
    if catalog is None:
        catalog_path = Path(__file__).with_name('software_catalog.json')
        catalog_data = json.loads(catalog_path.read_text(encoding='utf-8'))
        catalog = catalog_data.get('software_catalog', [])
    if not isinstance(catalog, list) or not catalog:
        raise ValueError('DLS 软件允许清单为空或格式错误')
    enabled = [item for item in catalog if isinstance(item, dict) and item.get('enabled', True)]
    ids = [item.get('id') for item in enabled]
    if len(ids) != len(set(ids)) or any(not isinstance(value, str) or not value for value in ids):
        raise ValueError('DLS 软件允许清单存在无效或重复 id')
    selected = list(packages or [])
    if action != 'status' and (not selected or any(x not in ids for x in selected)):
        raise ValueError('软件列表无效；仅允许 DLS 软件配置清单中已启用的项目')
    payload = base64.b64encode(json.dumps({'action': action, 'packages': selected,
        'catalog': enabled}, ensure_ascii=False).encode('utf-8')).decode('ascii')
    script = r'''import os,sys,json,base64,shutil,subprocess
req=json.loads(base64.b64decode('__DLS_SOFTWARE_B64__').decode('utf-8'))
action=req['action']; selected=req['packages']; catalog=req['catalog']
items={item['id']:item for item in catalog}
manager=next((m for m in ('apt','dnf','yum','zypper','apk') if shutil.which({'apt':'apt-get','dnf':'dnf','yum':'yum','zypper':'zypper','apk':'apk'}[m])),None)
def package_for(meta):
 return meta.get('packages',{}).get(manager) if manager else None
def binary_names(meta):
 value=meta.get('binaries',{'default':[meta['id']]})
 if isinstance(value,list): return value
 return value.get(manager,value.get('default',[meta['id']]))
def service_state(service):
 if not service: return None
 if shutil.which('systemctl'):
  active=subprocess.run(['systemctl','is-active',service],stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
  enabled=subprocess.run(['systemctl','is-enabled',service],stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
  return {'unit':service,'active':active.stdout.strip() or 'unknown',
          'enabled':enabled.stdout.strip() or 'unknown'}
 if shutil.which('rc-service'):
  status=subprocess.run(['rc-service',service,'status'],stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
  return {'unit':service,'active':'active' if status.returncode==0 else 'inactive','enabled':None}
 return {'unit':service,'active':'unknown','enabled':None}
def snapshot():
 out={}
 for name,meta in items.items():
  names=binary_names(meta)
  paths=[shutil.which(binary) for binary in names]
  found=[path for path in paths if path]
  item={'installed':bool(names) and len(found)==len(names),
        'binary':found[0] if found else None,
        'binaries':dict(zip(names,paths)),
        'package':package_for(meta),
        'uninstall_supported':bool(meta.get('uninstall_supported',True)) and
            manager not in meta.get('uninstall_blocked_managers',[])}
  service=meta.get('services',{}).get(manager) if manager else None
  if service:
   item['service']=service_state(service)
  out[name]=item
 return out
if action=='status':
 print(json.dumps({'result':'SOFTWARE_STATUS','package_manager':manager,'software':snapshot()},ensure_ascii=False)); raise SystemExit(0)
if os.geteuid()!=0: raise SystemExit('必须以 root 权限执行')
if not manager: raise SystemExit('未检测到 apt、dnf、yum、zypper 或 apk 软件包管理器')
if any(x not in items for x in selected): raise SystemExit('软件清单包含未允许的项目')
if action=='remove':
 blocked=[x for x in selected if manager in items[x].get('uninstall_blocked_managers',[])]
 unsupported=[x for x in selected if not items[x].get('uninstall_supported',True)]
 if blocked:
  if blocked==['arping']:
   raise SystemExit('当前发行版的 arping 由 iputils 共享软件包提供；卸载会影响 ping 等工具，因此拒绝卸载')
  raise SystemExit('当前发行版不支持安全卸载：'+', '.join(blocked))
 if unsupported: raise SystemExit('软件清单禁止卸载：'+', '.join(unsupported))
package_names=[]
for name in selected:
 pkg=package_for(items[name])
 if not pkg: raise SystemExit('软件 '+name+' 未配置当前软件包管理器 '+manager+' 的包名')
 if pkg not in package_names: package_names.append(pkg)
if action=='install':
 if manager=='apt': cmd=['apt-get','install','-y','--no-install-recommends']+package_names
 elif manager in ('dnf','yum'): cmd=[manager,'install','-y']+package_names
 elif manager=='zypper': cmd=['zypper','--non-interactive','install']+package_names
 else: cmd=['apk','add','--no-interactive']+package_names
else:
 if manager=='apt': cmd=['apt-get','remove','-y']+package_names
 elif manager in ('dnf','yum'): cmd=[manager,'remove','-y']+package_names
 elif manager=='zypper': cmd=['zypper','--non-interactive','remove']+package_names
 else: cmd=['apk','del']+package_names
env=os.environ.copy(); env['DEBIAN_FRONTEND']='noninteractive'
try: p=subprocess.run(cmd,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True,timeout=840,env=env)
except subprocess.TimeoutExpired: raise SystemExit('软件包操作超时；请重新查询软件状态确认是否部分完成')
if p.returncode:
 print(json.dumps({'result':'SOFTWARE_OPERATION_FAILED','action':action,'package_manager':manager,
  'command':cmd,'returncode':p.returncode,'stdout':p.stdout[-3000:],'stderr':p.stderr[-3000:],
  'software':snapshot()},ensure_ascii=False)); raise SystemExit(2)
print(json.dumps({'result':'SOFTWARE_OPERATION_COMPLETED','action':action,'package_manager':manager,
 'packages':selected,'package_names':package_names,'software':snapshot(),
 'stdout':p.stdout[-2000:]},ensure_ascii=False))
'''
    script = script.replace('__DLS_SOFTWARE_B64__', payload)
    return _exec_remote_python(host, user, port, script, password, identity_file, timeout)
