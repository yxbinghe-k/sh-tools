from __future__ import annotations
import base64, json, os, re, shlex, subprocess
from pathlib import Path
from typing import Dict, Optional
from .core import FINGERPRINT_RE, SERIAL_RE
from .country import validate_hostname

STATE_PATH = "/var/lib/rk3588-device-id/identity.state"
AUTH_PATH = "/var/lib/rk3588-device-id/authorization.json"


def parse_hostname_ip(hostname: str, allow_custom_country: bool = False) -> str:
    _, last_octet = validate_hostname(hostname, allow_custom=allow_custom_country)
    return "10.100.10.{}/24".format(last_octet)


def _parse_state(text: str) -> Dict[str, str]:
    result: Dict[str, str] = {}
    for line in text.splitlines():
        if "=" in line:
            key, value = line.split("=", 1); result[key.strip()] = value.strip()
    required = ("DEVICE_SERIAL", "FINGERPRINT", "STATUS", "CPU_SERIAL", "SOC_MODEL", "BOARD_MODEL", "RAM_TYPE", "RAM_SIZE_GIB", "EMMC_CID")
    missing = [k for k in required if not result.get(k)]
    if missing: raise ValueError("设备 identity.state 缺少字段：" + ", ".join(missing))
    if not SERIAL_RE.fullmatch(result["DEVICE_SERIAL"]) or not FINGERPRINT_RE.fullmatch(result["FINGERPRINT"]):
        raise ValueError("设备身份序列号或指纹格式无效")
    return result


# Read-only fallback. It does not install or invoke the first-stage script and does not write to device storage.
_REMOTE_READONLY = r'''python3 - <<'PYCODE'
import os,json,hashlib,platform,re,glob

def read(paths):
 for p in paths:
  try:
   with open(p,'r',encoding='utf-8',errors='replace') as f:
    v=f.read().strip()
   if v: return v
  except OSError: pass
 return ''
cpu=read(['/sys/devices/soc0/serial_number','/proc/device-tree/serial-number','/sys/firmware/devicetree/base/serial-number'])
model=read(['/proc/device-tree/model','/sys/firmware/devicetree/base/model'])
soc=read(['/sys/devices/soc0/machine','/sys/devices/soc0/family'])
board=read(['/sys/firmware/devicetree/base/compatible'])
mem=read(['/proc/meminfo'])
mt=read(['/etc/os-release'])
ram_kb=0
m=re.search(r'^MemTotal:\s+(\d+)',mem,re.M)
if m: ram_kb=int(m.group(1))
emmc=''
for p in glob.glob('/sys/class/block/mmcblk*/device/cid'):
 if re.search(r'mmcblk\d+/device/cid$',p):
  v=read([p])
  if v: emmc=v; break
host=platform.node().split('.')[0]
raw={'CPU_SERIAL':cpu,'SOC_MODEL':soc or platform.machine(),'BOARD_MODEL':model or board or 'unknown','RAM_TYPE':'unknown','RAM_SIZE_GIB':str(round(ram_kb/1024/1024,2)) if ram_kb else 'unknown','EMMC_CID':emmc or 'unknown'}
# Mark this identity as SSH-read-only provisional; it is not equivalent to first-stage identity proof.
material=json.dumps(raw,sort_keys=True,separators=(',',':')).encode()
fp=hashlib.sha256(material).hexdigest()
serial=fp[:10].upper()
state={'DEVICE_SERIAL':serial,'FINGERPRINT':fp,'STATUS':'IDENTITY_UNVERIFIED','IDENTITY_SOURCE':'SSH_READONLY_V1',**raw,'HOSTNAME':host,'OS_RELEASE':mt,'ARCH':platform.machine()}
print(json.dumps(state,ensure_ascii=False))
PYCODE
'''


def fetch_device_over_ssh(host: str, user: str = "root", port: int = 22,
                          identity_file: Optional[Path] = None, connect_timeout: int = 10,
                          command_timeout: int = 35, password: Optional[str] = None) -> Dict[str, str]:
    if not host or any(ch.isspace() for ch in host): raise ValueError("SSH host 不能为空或包含空白字符")
    if not user or any(ch.isspace() for ch in user): raise ValueError("SSH user 不能为空或包含空白字符")
    if not 1 <= int(port) <= 65535: raise ValueError("SSH port 必须在 1～65535 之间")
    if identity_file is not None and not Path(identity_file).expanduser().is_file(): raise FileNotFoundError("SSH 私钥文件不存在：{}".format(identity_file))
    # Prefer the existing identity record, but never require the first-stage script to be installed.
    remote = r'''set -eu
if [ -r "{state}" ]; then
  cat "{state}"
  printf '\n__DLS_SOURCE__STATE\n'
else
  {fallback}
  printf '\n__DLS_SOURCE__FALLBACK\n'
fi
printf '\n__DLS_AUTH__'
if [ -r "{auth}" ]; then cat "{auth}"; else printf 'NOT_FOUND'; fi
printf '\n__DLS_HOSTNAME__%s\n' "$(hostname -s)"
printf '__DLS_OS__'; cat /etc/os-release 2>/dev/null || true
printf '__DLS_ARCH__'; uname -m
printf '__DLS_N2N_BIN__'; command -v edge 2>/dev/null || true
printf '__DLS_N2N_SERVICE__'; if command -v systemctl >/dev/null 2>&1; then systemctl is-active edge.service 2>/dev/null || systemctl is-active edge 2>/dev/null || true; else printf 'unknown'; fi
printf '__DLS_EDGE_CONF__'; if [ -r /etc/n2n/edge.conf ]; then printf '/etc/n2n/edge.conf'; elif [ -r /etc/edge.conf ]; then printf '/etc/edge.conf'; else printf 'NOT_FOUND'; fi
if [ -r /etc/n2n/edge.conf ]; then printf '__DLS_EDGE_IP__'; sed -n 's/^[[:space:]]*-a[[:space:]=]*\([^[:space:]#]*\).*$/\1/p' /etc/n2n/edge.conf | head -n 1; elif [ -r /etc/edge.conf ]; then printf '__DLS_EDGE_IP__'; sed -n 's/^[[:space:]]*-a[[:space:]=]*\([^[:space:]#]*\).*$/\1/p' /etc/edge.conf | head -n 1; else printf '__DLS_EDGE_IP__'; fi
printf '__DLS_N2N_IFACE_IPS__'; if command -v ip >/dev/null 2>&1; then ip -o -4 addr show 2>/dev/null | awk '{{print $4}}' | grep '^10\.100\.10\.' | paste -sd, - || true; fi
'''.format(state=STATE_PATH, auth=AUTH_PATH, fallback=_REMOTE_READONLY)
    if password is not None:
        import paramiko
        client=paramiko.SSHClient(); client.load_system_host_keys()
        try: client.load_host_keys('/etc/ssh/ssh_known_hosts')
        except OSError: pass
        client.set_missing_host_key_policy(paramiko.RejectPolicy())
        try:
            client.connect(hostname=host,port=int(port),username=user,password=password,timeout=connect_timeout,banner_timeout=connect_timeout,auth_timeout=connect_timeout,allow_agent=False,look_for_keys=False)
            _,stdout,stderr=client.exec_command(remote,timeout=command_timeout)
            out=stdout.read().decode('utf-8','replace'); err=stderr.read().decode('utf-8','replace'); rc=stdout.channel.recv_exit_status()
        finally: client.close()
        if rc: raise RuntimeError('SSH 设备预检失败（退出码 {}）：{}'.format(rc,err[:1200]))
    else:
        cmd=['ssh','-p',str(int(port)),'-o','BatchMode=yes','-o','ConnectTimeout={}'.format(connect_timeout),'-o','StrictHostKeyChecking=yes','-o','ServerAliveInterval=5','-o','ServerAliveCountMax=2']
        if identity_file: cmd += ['-i',str(Path(identity_file).expanduser())]
        cmd += ['{}@{}'.format(user,host),'sh -c {}'.format(shlex.quote(remote))]
        env=os.environ.copy(); env['HOME']=str(Path.home())
        proc=subprocess.run(cmd,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True,timeout=command_timeout,check=False,env=env)
        if proc.returncode: raise RuntimeError('SSH 设备预检失败（退出码 {}）：{}'.format(proc.returncode,(proc.stderr or proc.stdout)[:1200]))
        out=proc.stdout
    # Split machine-readable blocks. State file may be absent; fallback JSON is emitted first.
    try:
        hostname=out.rsplit('__DLS_HOSTNAME__',1)[1].splitlines()[0].strip()
        before=out.split('__DLS_AUTH__',1)[0]
        auth_part=(out.split('__DLS_AUTH__',1)[1].split('__DLS_HOSTNAME__',1)[0].strip() if '__DLS_AUTH__' in out else '')
        source='SSH_READONLY_V1' if '__DLS_SOURCE__FALLBACK' in before else 'STATE'
        body=before.split('__DLS_SOURCE__',1)[0].strip()
        if source == 'STATE': state=_parse_state(body)
        else:
            # The fallback emits one JSON object; remove shell marker framing.
            obj=next((ln for ln in body.splitlines() if ln.startswith('{') and ln.endswith('}')),None)
            if not obj: raise ValueError('只读硬件采集没有返回有效 JSON')
            state=json.loads(obj)
        if not isinstance(state,dict): raise ValueError('设备身份数据格式无效')
        state['HOSTNAME']=hostname; state['IDENTITY_SOURCE']=source
        state['AUTHORIZATION_RAW']=auth_part if auth_part != 'NOT_FOUND' else ''
        state['AUTHORIZATION_PRESENT']=bool(auth_part and auth_part != 'NOT_FOUND')
        state['AUTHORIZATION_STATUS']='PRESENT_UNVERIFIED' if state['AUTHORIZATION_PRESENT'] else 'NOT_FOUND'
        try: state['N2N_IP']=parse_hostname_ip(hostname)
        except ValueError: state['N2N_IP']=''
        # Additional platform facts are useful for later capability checks.
        def marker_value(name, end=None):
            marker='__DLS_'+name+'__'
            if marker not in out: return ''
            value=out.split(marker,1)[1]
            if end and end in value: value=value.split(end,1)[0]
            return value.splitlines()[0].strip() if value.splitlines() else ''
        if '__DLS_ARCH__' in out: state['ARCH']=marker_value('ARCH','__DLS_N2N_BIN__')
        if '__DLS_OS__' in out: state['OS_RELEASE']=out.split('__DLS_OS__',1)[1].split('__DLS_ARCH__',1)[0].strip()
        state['N2N_BINARY']=marker_value('N2N_BIN','__DLS_N2N_SERVICE__')
        state['N2N_SERVICE']=marker_value('N2N_SERVICE','__DLS_EDGE_CONF__')
        state['EDGE_CONF_PATH']=marker_value('EDGE_CONF','__DLS_EDGE_IP__')
        state['EDGE_CONFIG_IP']=marker_value('EDGE_IP','__DLS_N2N_IFACE_IPS__')
        state['N2N_INTERFACE_IPS']=marker_value('N2N_IFACE_IPS')
        state['N2N_INSTALLED']=bool(state['N2N_BINARY'] or state['EDGE_CONF_PATH'] not in ('', 'NOT_FOUND'))
        return state
    except Exception as exc:
        raise ValueError('SSH 设备预检数据解析失败：{}'.format(exc)) from exc


def archive_device_authorization(host: str, user: str, port: int,
                                 password: Optional[str] = None,
                                 identity_file: Optional[str] = None,
                                 timeout: int = 20,
                                 revocation_record: Optional[Dict[str, str]] = None):
    """Keep authorization.json in place and write separate revocation evidence."""
    from datetime import datetime, timezone
    record = dict(revocation_record or {})
    record.setdefault('event', 'DEVICE_AUTHORIZATION_REVOKED')
    record.setdefault('record_version', 1)
    record.setdefault('recorded_at', datetime.now(timezone.utc).isoformat().replace('+00:00', 'Z'))
    payload = base64.b64encode(json.dumps(record, ensure_ascii=False, sort_keys=True).encode('utf-8')).decode('ascii')
    script = r'''import os,sys,json,base64,datetime,tempfile
src='/var/lib/rk3588-device-id/authorization.json'
root='/var/lib/rk3588-device-id/history/revoked-authorization'
if os.geteuid()!=0: raise SystemExit('必须以 root 权限执行')
record=json.loads(base64.b64decode(sys.argv[1]).decode('utf-8'))
os.makedirs(root,mode=0o700,exist_ok=True)
os.chmod(root,0o700)
stamp=datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%SZ')
serial=''.join(c for c in str(record.get('serial','UNKNOWN')) if c.isalnum()) or 'UNKNOWN'
dst=os.path.join(root,'revocation-'+serial+'-'+stamp+'.json')
if os.path.exists(dst): raise SystemExit('目标撤销凭据已存在，拒绝覆盖：'+dst)
fd,tmp=tempfile.mkstemp(prefix='.dls-revocation-',dir=root)
try:
 with os.fdopen(fd,'w',encoding='utf-8') as f:
  json.dump(record,f,ensure_ascii=False,indent=2,sort_keys=True); f.write('\n'); f.flush(); os.fsync(f.fileno())
 os.chmod(tmp,0o600); os.replace(tmp,dst)
finally:
 if os.path.exists(tmp): os.unlink(tmp)
print(json.dumps({'result':'REVOCATION_EVIDENCE_RECORDED','revocation_record_path':dst,
 'authorization_file':'PRESENT_RETAINED' if os.path.isfile(src) else 'NOT_FOUND',
 'authorization_path':src if os.path.isfile(src) else None},ensure_ascii=False))
'''
    python_command = 'python3 -c {} {}'.format(shlex.quote(script), shlex.quote(payload))
    command = 'if [ "$(id -u)" -eq 0 ]; then {}; else sudo -n {}; fi'.format(python_command, python_command)
    try:
        import paramiko
    except ImportError as exc:
        raise RuntimeError('SSH 授权撤销需要 Paramiko') from exc
    client = paramiko.SSHClient()
    client.load_system_host_keys()
    try:
        client.load_host_keys('/etc/ssh/ssh_known_hosts')
    except OSError:
        pass
    client.set_missing_host_key_policy(paramiko.RejectPolicy())
    try:
        kwargs = {'hostname': host, 'port': int(port), 'username': user,
                  'timeout': timeout, 'banner_timeout': timeout,
                  'auth_timeout': timeout, 'allow_agent': password is None,
                  'look_for_keys': password is None}
        if password is not None:
            kwargs['password'] = password
        if identity_file:
            kwargs['key_filename'] = identity_file
        client.connect(**kwargs)
        _, stdout, stderr = client.exec_command(command, timeout=timeout)
        out = stdout.read().decode('utf-8', 'replace')
        err = stderr.read().decode('utf-8', 'replace')
        status = stdout.channel.recv_exit_status()
        if status:
            raise RuntimeError('设备端撤销凭据写入失败：' + (err or out).strip()[:1200])
        try:
            return json.loads(out.strip().splitlines()[-1])
        except Exception as exc:
            raise RuntimeError('设备端撤销凭据返回内容无法解析：' + out[:1000]) from exc
    finally:
        client.close()


def _exec_remote_python(host: str, user: str, port: int, script: str,
                        password: Optional[str] = None,
                        identity_file: Optional[str] = None, timeout: int = 20):
    """Execute a self-contained Python maintenance script over verified SSH."""
    payload = base64.b64encode(script.encode('utf-8')).decode('ascii')
    python_command = "python3 -c {}".format(shlex.quote(
        "import base64;exec(base64.b64decode('" + payload + "'))"))
    command = 'if [ "$(id -u)" -eq 0 ]; then {}; else sudo -n {}; fi'.format(
        python_command, python_command)
    if password is None:
        cmd = ['ssh', '-p', str(int(port)), '-o', 'BatchMode=yes',
               '-o', 'ConnectTimeout={}'.format(timeout),
               '-o', 'StrictHostKeyChecking=yes', '-o', 'ServerAliveInterval=5',
               '-o', 'ServerAliveCountMax=2']
        if identity_file:
            cmd += ['-i', str(Path(identity_file).expanduser())]
        cmd += ['{}@{}'.format(user, host), command]
        env = os.environ.copy()
        env['HOME'] = str(Path.home())
        proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              text=True, timeout=timeout, check=False, env=env)
        out = proc.stdout or ''
        if proc.returncode:
            raise RuntimeError((proc.stderr or out).strip()[:1200] or 'SSH 远程维护失败')
    else:
        try:
            import paramiko
        except ImportError as exc:
            raise RuntimeError('SSH 密码认证远程维护需要 Paramiko') from exc
        client = paramiko.SSHClient()
        client.load_system_host_keys()
        try:
            client.load_host_keys('/etc/ssh/ssh_known_hosts')
        except OSError:
            pass
        client.set_missing_host_key_policy(paramiko.RejectPolicy())
        try:
            client.connect(hostname=host, port=int(port), username=user,
                           password=password, timeout=timeout, banner_timeout=timeout,
                           auth_timeout=timeout, allow_agent=False, look_for_keys=False)
            _, stdout, stderr = client.exec_command(command, timeout=timeout)
            out = stdout.read().decode('utf-8', 'replace')
            err = stderr.read().decode('utf-8', 'replace')
            status = stdout.channel.recv_exit_status()
            if status:
                raise RuntimeError((err or out).strip()[:1200] or 'SSH 远程维护失败')
        finally:
            client.close()
    try:
        return json.loads(out.strip().splitlines()[-1])
    except Exception as exc:
        raise RuntimeError('远程命令返回内容无法解析：' + out[:1000]) from exc


def ensure_hosts_entry_over_ssh(host: str, user: str, port: int,
                                password: Optional[str] = None,
                                identity_file: Optional[str] = None,
                                timeout: int = 20):
    """Back up /etc/hosts and add the current static hostname only when missing."""
    script = r'''import os,re,shutil,tempfile,datetime,json,subprocess,stat
if os.geteuid()!=0: raise SystemExit('必须以 root 权限执行')
try:
 hostname=subprocess.check_output(['hostname','-s'],text=True,stderr=subprocess.PIPE).strip()
 with open('/etc/hostname','r',encoding='utf-8') as f: configured=f.read().strip().splitlines()[0].strip()
except Exception as exc:
 print(json.dumps({'result':'HOSTNAME_READ_FAILED','error':str(exc)},ensure_ascii=False)); raise SystemExit(0)
if not hostname or hostname != configured:
 print(json.dumps({'result':'HOSTNAME_MISMATCH','hostname':hostname,'etc_hostname':configured,'changed':False},ensure_ascii=False)); raise SystemExit(0)
if not re.fullmatch(r'[A-Za-z0-9](?:[A-Za-z0-9.-]{0,251}[A-Za-z0-9])?',hostname):
 print(json.dumps({'result':'HOSTNAME_INVALID','hostname':hostname,'changed':False},ensure_ascii=False)); raise SystemExit(0)
path='/etc/hosts'
with open(path,'r',encoding='utf-8',errors='replace',newline='') as f: content=f.read()
lines=content.splitlines(keepends=True)
for line in lines:
 body=line.split('#',1)[0].split()
 if len(body)>=2 and hostname.lower() in [x.lower() for x in body[1:]]:
  print(json.dumps({'result':'HOSTS_ENTRY_PRESENT','hostname':hostname,'changed':False},ensure_ascii=False)); raise SystemExit(0)
idx=None
for i,line in enumerate(lines):
 body=line.split('#',1)[0].split()
 if len(body)>=2 and body[0]=='127.0.1.1': idx=i; break
if idx is not None:
 line=lines[idx]
 newline='\r\n' if line.endswith('\r\n') else ('\n' if line.endswith('\n') else '')
 raw=line[:-len(newline)] if newline else line
 if '#' in raw:
  before,comment=raw.split('#',1); updated=before.rstrip()+' '+hostname+' #'+comment
 else: updated=raw.rstrip()+' '+hostname
 lines[idx]=updated+newline
else:
 if content and not content.endswith(('\n','\r')): lines.append('\n')
 lines.append('127.0.1.1 '+hostname+'\n')
updated=''.join(lines)
stamp=datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%SZ')
backup=path+'.dls-'+stamp+'.bak'
if os.path.exists(backup): raise SystemExit('备份文件已存在，拒绝覆盖：'+backup)
shutil.copy2(path,backup)
st=os.stat(path)
fd,tmp=tempfile.mkstemp(prefix='.hosts.dls-',dir='/etc')
try:
 with os.fdopen(fd,'w',encoding='utf-8',newline='') as f:
  f.write(updated); f.flush(); os.fsync(f.fileno())
 os.chmod(tmp,stat.S_IMODE(st.st_mode)); os.chown(tmp,st.st_uid,st.st_gid)
 os.replace(tmp,path)
 dfd=os.open('/etc',os.O_RDONLY)
 try: os.fsync(dfd)
 finally: os.close(dfd)
finally:
 if os.path.exists(tmp): os.unlink(tmp)
print(json.dumps({'result':'HOSTS_ENTRY_ADDED','hostname':hostname,'changed':True,'backup':backup,'path':path},ensure_ascii=False))
'''
    return _exec_remote_python(host, user, port, script, password, identity_file, timeout)


def install_device_authorization(host: str, user: str, port: int, authorization: Dict,
                                 password: Optional[str] = None,
                                 identity_file: Optional[str] = None,
                                 timeout: int = 20):
    """Install a server-signed authorization JSON without deleting prior evidence."""
    payload = base64.b64encode(json.dumps(authorization, ensure_ascii=False,
                                          sort_keys=True, separators=(',', ':')).encode('utf-8')).decode('ascii')
    script = r'''import os,sys,json,base64,datetime,tempfile,shutil,hashlib
if os.geteuid()!=0: raise SystemExit('必须以 root 权限执行')
root='/var/lib/rk3588-device-id'
src=os.path.join(root,'authorization.json')
history=os.path.join(root,'history','authorization')
os.makedirs(root,mode=0o700,exist_ok=True); os.chmod(root,0o700)
obj=json.loads(base64.b64decode(sys.argv[1]).decode('utf-8'))
if obj.get('payload',{}).get('schema')!='DLS-AUTHORIZATION-V1' or not obj.get('signature'):
 raise SystemExit('授权 JSON 格式无效')
raw=(json.dumps(obj,ensure_ascii=False,indent=2,sort_keys=True)+'\n').encode('utf-8')
if os.path.isfile(src):
 old=open(src,'rb').read()
 if old==raw:
  print(json.dumps({'result':'AUTHORIZATION_ALREADY_PRESENT','authorization_path':src,'history_path':None},ensure_ascii=False)); raise SystemExit(0)
 os.makedirs(history,mode=0o700,exist_ok=True); os.chmod(history,0o700)
 old_id='unknown'
 try: old_id=json.loads(old.decode('utf-8')).get('payload',{}).get('license_id','unknown')
 except Exception: pass
 safe=''.join(c for c in str(old_id) if c.isalnum() or c in '-_') or 'unknown'
 stamp=datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%SZ')
 hist=os.path.join(history,'authorization-'+safe+'-'+stamp+'.json')
 if os.path.exists(hist): raise SystemExit('历史授权文件目标已存在，拒绝覆盖：'+hist)
 shutil.copy2(src,hist); os.chmod(hist,0o600)
else: hist=None
fd,tmp=tempfile.mkstemp(prefix='.authorization.',dir=root)
try:
 with os.fdopen(fd,'wb') as f: f.write(raw); f.flush(); os.fsync(f.fileno())
 os.chmod(tmp,0o600); os.replace(tmp,src)
 dfd=os.open(root,os.O_RDONLY)
 try: os.fsync(dfd)
 finally: os.close(dfd)
finally:
 if os.path.exists(tmp): os.unlink(tmp)
print(json.dumps({'result':'AUTHORIZATION_INSTALLED','authorization_path':src,'history_path':hist,
 'license_id':obj['payload'].get('license_id'),'signature_verification':'NOT_IMPLEMENTED_ON_DEVICE'},ensure_ascii=False))
'''
    # The payload is passed as argv[1] to the decoded script.
    # Append the payload as a safely quoted argument to the decoded remote script.
    payload_script = "import base64,sys;exec(base64.b64decode('{}'))".format(
        base64.b64encode(script.encode('utf-8')).decode('ascii'))
    # Build the same strict-host-key Paramiko execution path with one explicit argument.
    python_command = 'python3 -c {} {}'.format(shlex.quote(payload_script), shlex.quote(payload))
    command = 'if [ "$(id -u)" -eq 0 ]; then {}; else sudo -n {}; fi'.format(python_command, python_command)
    try:
        import paramiko
    except ImportError as exc:
        raise RuntimeError('SSH 授权交付需要 Paramiko') from exc
    client = paramiko.SSHClient(); client.load_system_host_keys()
    try: client.load_host_keys('/etc/ssh/ssh_known_hosts')
    except OSError: pass
    client.set_missing_host_key_policy(paramiko.RejectPolicy())
    try:
        kwargs={'hostname':host,'port':int(port),'username':user,'timeout':timeout,
                'banner_timeout':timeout,'auth_timeout':timeout,'allow_agent':password is None,
                'look_for_keys':password is None}
        if password is not None: kwargs['password']=password
        if identity_file: kwargs['key_filename']=identity_file
        client.connect(**kwargs)
        _,stdout,stderr=client.exec_command(command,timeout=timeout)
        out=stdout.read().decode('utf-8','replace'); err=stderr.read().decode('utf-8','replace')
        status=stdout.channel.recv_exit_status()
        if status: raise RuntimeError('设备端授权 JSON 写入失败：'+(err or out).strip()[:1200])
        try: return json.loads(out.strip().splitlines()[-1])
        except Exception as exc: raise RuntimeError('设备端授权交付返回内容无法解析：'+out[:1000]) from exc
    finally: client.close()


def enroll_device_agent_over_ssh(host: str, user: str, port: int, server_public_key_path: Path,
                                 password: Optional[str] = None,
                                 identity_file: Optional[str] = None, timeout: int = 30):
    """Install the independent device agent and create a software-protected Ed25519 keypair."""
    agent_path = Path(__file__).with_name("device_agent.py")
    if not agent_path.is_file():
        raise FileNotFoundError("设备端授权验证程序不存在：{}".format(agent_path))
    if not Path(server_public_key_path).is_file():
        raise FileNotFoundError("服务器 Ed25519 公钥不存在：{}".format(server_public_key_path))
    agent_b64 = base64.b64encode(agent_path.read_bytes()).decode("ascii")
    server_pub_b64 = base64.b64encode(Path(server_public_key_path).read_bytes()).decode("ascii")
    script = r'''import os,base64,subprocess,tempfile,hashlib,json,datetime,shutil,stat,fcntl
if os.geteuid()!=0: raise SystemExit('必须以 root 权限执行')
if not shutil.which('openssl'): raise SystemExit('设备缺少 openssl，无法执行 Ed25519 操作')
os.umask(0o077)
root='/var/lib/rk3588-device-id'
agent='/usr/local/sbin/dls-device-agent'
server_dir='/etc/device-license'
server_pub=os.path.join(server_dir,'server-ed25519-public.pem')
private=os.path.join(root,'device-ed25519-private.pem')
public=os.path.join(root,'device-ed25519-public.pem')
if os.path.islink(root) or os.path.islink(server_dir) or os.path.islink(private) or os.path.islink(public) or os.path.islink(agent) or os.path.islink(server_pub):
 raise SystemExit('检测到密钥、目录或 Agent 路径为符号链接，拒绝操作')
os.makedirs(root,mode=0o700,exist_ok=True)
if os.stat(root).st_uid!=0: raise SystemExit('设备身份目录不是 root 所有，拒绝创建密钥')
os.chmod(root,0o700)
lock_path=os.path.join(root,'device-agent.lock')
if os.path.islink(lock_path): raise SystemExit('设备 Agent 锁文件是符号链接，拒绝操作')
lock=open(lock_path,'a+')
os.chmod(lock_path,0o600); fcntl.flock(lock.fileno(),fcntl.LOCK_EX)
os.makedirs(server_dir,mode=0o755,exist_ok=True)
if os.stat(server_dir).st_uid!=0: raise SystemExit('服务器公钥目录不是 root 所有，拒绝操作')
os.chmod(server_dir,0o755)
if os.path.exists(server_pub) and os.stat(server_pub).st_uid!=0: raise SystemExit('服务器公钥文件不是 root 所有，拒绝使用')
agent_data=base64.b64decode('__AGENT__')
server_data=base64.b64decode('__SERVER_PUB__')
if os.path.exists(server_pub):
 with open(server_pub,'rb') as f: old=f.read()
 if old!=server_data: raise SystemExit('服务器公钥已存在且内容不同；拒绝自动轮换')
else:
 fd,tmp=tempfile.mkstemp(prefix='.server-key.',dir=server_dir)
 with os.fdopen(fd,'wb') as f: f.write(server_data); f.flush(); os.fsync(f.fileno())
 os.chmod(tmp,0o644); os.replace(tmp,server_pub)
if os.path.exists(private):
 if not os.path.isfile(private): raise SystemExit('设备私钥路径不是普通文件')
 if os.stat(private).st_uid!=0: raise SystemExit('设备私钥不是 root 所有，拒绝使用')
 os.chmod(private,0o600)
 fd,tmp=tempfile.mkstemp(prefix='.device-pub.',dir=root); os.close(fd)
 try:
  subprocess.run(['openssl','pkey','-in',private,'-pubout','-out',tmp],check=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
  with open(tmp,'rb') as f: derived=f.read()
 finally:
  if os.path.exists(tmp): os.unlink(tmp)
 if os.path.exists(public):
  if os.stat(public).st_uid!=0: raise SystemExit('设备公钥不是 root 所有，拒绝使用')
  with open(public,'rb') as f: existing_public=f.read()
  if existing_public!=derived: raise SystemExit('设备公钥与私钥不匹配，拒绝覆盖')
 else:
  fd,tmp=tempfile.mkstemp(prefix='.device-pub.',dir=root)
  with os.fdopen(fd,'wb') as f: f.write(derived); f.flush(); os.fsync(f.fileno())
  os.chmod(tmp,0o644); os.replace(tmp,public)
else:
 if os.path.exists(public): raise SystemExit('设备公钥存在但私钥缺失；拒绝生成新密钥覆盖原配对')
 fd,tmp=tempfile.mkstemp(prefix='.device-key.',dir=root); os.close(fd); os.unlink(tmp)
 try:
  subprocess.run(['openssl','genpkey','-algorithm','ED25519','-out',tmp],check=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
  os.chmod(tmp,0o600); os.replace(tmp,private)
 finally:
  if os.path.exists(tmp): os.unlink(tmp)
 fd,tmp=tempfile.mkstemp(prefix='.device-pub.',dir=root)
 try:
  subprocess.run(['openssl','pkey','-in',private,'-pubout','-out',tmp],check=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
  os.chmod(tmp,0o644); os.replace(tmp,public)
 finally:
  if os.path.exists(tmp): os.unlink(tmp)
if os.path.exists(agent):
 if os.stat(agent).st_uid!=0: raise SystemExit('设备 Agent 文件不是 root 所有，拒绝覆盖')
 with open(agent,'rb') as f: existing_agent=f.read()
else:
 existing_agent=agent_data
if os.path.exists(agent) and existing_agent!=agent_data:
 stamp=datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%SZ')
 backup=agent+'.dls-'+stamp+'.bak'
 if os.path.exists(backup): raise SystemExit('Agent 备份文件已存在，拒绝覆盖')
 shutil.copy2(agent,backup); os.chmod(backup,0o700)
os.makedirs(os.path.dirname(agent),mode=0o755,exist_ok=True)
if os.stat(os.path.dirname(agent)).st_uid!=0: raise SystemExit('Agent 安装目录不是 root 所有，拒绝操作')
fd,tmp=tempfile.mkstemp(prefix='.dls-device-agent.',dir=os.path.dirname(agent))
try:
 with os.fdopen(fd,'wb') as f: f.write(agent_data); f.flush(); os.fsync(f.fileno())
 os.chmod(tmp,0o755); os.replace(tmp,agent)
finally:
 if os.path.exists(tmp): os.unlink(tmp)
with open(public,'r',encoding='ascii') as f: public_pem=f.read()
raw=subprocess.check_output(['openssl','pkey','-pubin','-in',public,'-outform','DER'])[-32:]
key_id=hashlib.sha256(raw).hexdigest()[:16]
print(json.dumps({'result':'DEVICE_AGENT_ENROLLED','device_public_key_pem':public_pem,
 'device_key_id':key_id,'private_key_path':private,'public_key_path':public,
 'agent_path':agent,'server_public_key_path':server_pub,
 'private_key_protection':'ROOT_ONLY_0600_SOFTWARE_KEY'},ensure_ascii=False))
lock.close()
'''.replace('__AGENT__', agent_b64).replace('__SERVER_PUB__', server_pub_b64)
    return _exec_remote_python(host, user, port, script, password, identity_file, timeout)


def run_device_agent_over_ssh(host: str, user: str, port: int, action: str,
                              challenge: Optional[Dict] = None,
                              password: Optional[str] = None,
                              identity_file: Optional[str] = None, timeout: int = 20):
    if action not in ('verify', 'sign-challenge', 'verify-and-sign'):
        raise ValueError('设备 Agent 操作无效')
    if action == 'verify':
        args = "['/usr/local/sbin/dls-device-agent','verify']"
    else:
        if not isinstance(challenge, dict):
            raise ValueError('设备挑战内容缺失')
        encoded = base64.b64encode(json.dumps(challenge, ensure_ascii=False, sort_keys=True,
                                              separators=(',', ':')).encode('utf-8')).decode('ascii')
        args = "['/usr/local/sbin/dls-device-agent', {!r}, {!r}]".format(action, encoded)
    script = """import subprocess,json,sys
cmd={args}
proc=subprocess.run(cmd,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
if proc.stdout.strip(): print(proc.stdout.strip().splitlines()[-1])
if proc.returncode: raise SystemExit(proc.stderr.strip() or 'device agent failed')
""".format(args=args)
    return _exec_remote_python(host, user, port, script, password, identity_file, timeout)


def verify_device_authorization_over_ssh(host: str, user: str, port: int, challenge: Dict,
                                         password: Optional[str] = None,
                                         identity_file: Optional[str] = None, timeout: int = 25):
    """Verify the server-signed license on the device, then sign a one-time challenge."""
    return run_device_agent_over_ssh(host, user, port, 'verify-and-sign', challenge,
                                     password, identity_file, timeout)
