from __future__ import annotations
import base64
import hmac
import html
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse
from .core import LicenseStore


def serve(root, host='127.0.0.1', port=8080):
    username = os.environ.get('DLS_WEB_USER', '')
    password = os.environ.get('DLS_WEB_PASSWORD', '')
    if not username or not password:
        raise RuntimeError('Web 查询服务必须设置 DLS_WEB_USER 和 DLS_WEB_PASSWORD；未设置时拒绝启动')
    store = LicenseStore(root)

    def public_device(row):
        allowed = ('serial','barcode','hostname','country_code','country_name','n2n_ip',
                   'identity_status','registered_at','updated_at','manufacturer',
                   'product_model','product_series','material_code','production_date')
        result = {key: row.get(key) for key in allowed}
        hardware = row.get('hardware') or {}
        result['hardware'] = {key: hardware.get(key) for key in
                             ('CPU_SERIAL','SOC_MODEL','BOARD_MODEL','RAM_TYPE','RAM_SIZE_GIB','EMMC_CID')}
        return result

    def list_rows():
        with store.connect() as con:
            return [dict(r) for r in con.execute("""SELECT d.serial,d.barcode,d.hostname,d.country_code,
                c.name_en AS country_name,d.n2n_ip,d.identity_status,d.registered_at,d.updated_at,
                p.manufacturer,p.product_model,p.product_series,p.material_code,b.production_date
                FROM production_devices d LEFT JOIN countries c ON c.alpha2=d.country_code
                LEFT JOIN products p ON p.id=d.product_id LEFT JOIN production_batches b ON b.id=d.batch_id
                ORDER BY d.registered_at,d.serial""").fetchall()]

    class Handler(BaseHTTPRequestHandler):
        def _authorized(self):
            header = self.headers.get('Authorization', '')
            if not header.startswith('Basic '):
                return False
            try:
                decoded = base64.b64decode(header[6:], validate=True).decode('utf-8')
                supplied_user, supplied_pass = decoded.split(':', 1)
            except Exception:
                return False
            return hmac.compare_digest(supplied_user, username) and hmac.compare_digest(supplied_pass, password)

        def _send(self, status, body, content_type='text/html; charset=utf-8'):
            data = body.encode('utf-8')
            self.send_response(status)
            self.send_header('Content-Type', content_type)
            self.send_header('Content-Length', str(len(data)))
            self.send_header('X-Content-Type-Options', 'nosniff')
            self.send_header('Cache-Control', 'no-store')
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            if not self._authorized():
                self.send_response(401)
                self.send_header('WWW-Authenticate', 'Basic realm="DLS read-only"')
                self.send_header('Content-Length', '0')
                self.end_headers()
                return
            path = urlparse(self.path).path
            if path == '/api/devices':
                self._send(200, json.dumps([public_device(row) for row in list_rows()], ensure_ascii=False), 'application/json; charset=utf-8')
                return
            if path.startswith('/api/devices/'):
                serial = path.rsplit('/', 1)[-1]
                try:
                    detail = store.show_production_device(serial)
                except KeyError:
                    self._send(404, '{"error":"device_not_found"}', 'application/json; charset=utf-8')
                    return
                self._send(200, json.dumps(public_device(detail), ensure_ascii=False), 'application/json; charset=utf-8')
                return
            if path == '/':
                rows = list_rows()
                body_rows = ''.join('<tr>' + ''.join('<td>{}</td>'.format(html.escape(str(row.get(k) or '')))
                    for k in ('serial','barcode','manufacturer','product_model','hostname','n2n_ip','identity_status','registered_at')) + '</tr>' for row in rows)
                page = '''<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>DLS 设备查询</title><style>body{font:15px system-ui;margin:2rem;color:#222}table{border-collapse:collapse;width:100%}th,td{border:1px solid #ddd;padding:.55rem;text-align:left}th{background:#f3f3f3}code{white-space:nowrap}</style><h1>设备注册查询（只读）</h1><p>当前记录：%d 台</p><table><thead><tr><th>硬件序列号</th><th>条形码</th><th>制造商</th><th>产品型号</th><th>Hostname</th><th>n2n IP</th><th>身份状态</th><th>注册时间</th></tr></thead><tbody>%s</tbody></table></html>''' % (len(rows), body_rows)
                self._send(200, page)
                return
            self._send(404, 'Not Found', 'text/plain; charset=utf-8')

        def do_POST(self):
            self._send(405, 'Method Not Allowed', 'text/plain; charset=utf-8')

        def log_message(self, fmt, *args):
            print('[DLS-WEB] ' + fmt % args)

    print('DLS read-only web listening on http://{}:{}/'.format(host, port))
    ThreadingHTTPServer((host, port), Handler).serve_forever()
