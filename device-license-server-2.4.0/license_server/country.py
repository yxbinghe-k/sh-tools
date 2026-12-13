from __future__ import annotations
import json
from pathlib import Path

_COUNTRIES = json.loads((Path(__file__).with_name('countries.json')).read_text(encoding='utf-8'))
COUNTRY_MAP = {item['code']: item['name_en'] for item in _COUNTRIES}

def validate_hostname(hostname: str, allow_custom: bool = False) -> tuple[str, int]:
    import re
    match = re.fullmatch(r'([A-Z]{2})-([0-9]{1,3})', hostname.strip())
    if not match:
        raise ValueError('Hostname 必须符合 ISO 国家代码-设备编号格式，例如 JP-120')
    code, number = match.group(1), int(match.group(2))
    if code not in COUNTRY_MAP and not allow_custom:
        raise ValueError('不支持的 ISO 3166-1 alpha-2 国家/地区代码：' + code + '；如需使用自定义代码，请选择自定义模式')
    if not 1 <= number <= 254:
        raise ValueError('设备编号必须在 1～254 之间')
    return code, number
