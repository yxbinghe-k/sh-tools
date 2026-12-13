import tempfile
import ast
import io
import contextlib
import subprocess
import unittest
import sqlite3
from pathlib import Path
from unittest.mock import patch, Mock
from types import SimpleNamespace

from license_server.core import LicenseStore, canonical_json
from license_server.ssh import parse_hostname_ip, fetch_device_over_ssh, archive_device_authorization
from license_server import remote
from license_server import interactive


STATE = {
    "DEVICE_SERIAL": "A1B2C3D4E5",
    "FINGERPRINT": "a" * 64,
    "STATUS": "PENDING_AUTH",
    "CPU_SERIAL": "c4590e5758924a9e",
    "SOC_MODEL": "RK3588",
    "BOARD_MODEL": "RK3588 DXB LP4 V10 Board",
    "RAM_TYPE": "LP4",
    "RAM_SIZE_GIB": "16",
    "EMMC_CID": "51010144473658414bb20049526bac00",
    "HOSTNAME": "JP-120",
    "N2N_IP": "10.100.10.120/24",
}


class RegistrationTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = LicenseStore(Path(self.tmp.name))

    def tearDown(self):
        self.tmp.cleanup()

    def register(self, state=None, **kwargs):
        return self.store.register_ssh_device(
            state or dict(STATE), "192.0.2.10", "root", 22, None,
            "unit-test", **kwargs)

    def test_2_2_database_migration_adds_country_code_without_losing_device(self):
        root = Path(self.tmp.name) / "old-2.2"
        db = root / "data" / "license.sqlite3"
        db.parent.mkdir(parents=True, exist_ok=True)
        con = sqlite3.connect(str(db))
        con.execute("""CREATE TABLE production_devices (
            serial TEXT PRIMARY KEY, fingerprint TEXT NOT NULL, hostname TEXT NOT NULL,
            n2n_ip TEXT NOT NULL, barcode TEXT NOT NULL, product_id INTEGER, batch_id INTEGER,
            identity_status TEXT NOT NULL, ssh_host TEXT NOT NULL, ssh_user TEXT NOT NULL,
            ssh_port INTEGER NOT NULL, ssh_identity_file TEXT, registered_at TEXT NOT NULL,
            updated_at TEXT NOT NULL, hardware_json TEXT NOT NULL, UNIQUE(hostname), UNIQUE(n2n_ip)
        )""")
        con.execute("""INSERT INTO production_devices VALUES(
            'A1B2C3D4E5', ?, 'JP-120', '10.100.10.120/24', '0000000001', NULL, NULL,
            'PENDING_AUTH', '192.0.2.10', 'root', 22, NULL, '2026-11-05T00:00:00Z',
            '2026-11-05T00:00:00Z', '{}')""", ('a' * 64,))
        con.commit(); con.close()
        migrated = LicenseStore(root)
        row = migrated.show_production_device('A1B2C3D4E5')
        self.assertEqual(row['hostname'], 'JP-120')
        self.assertEqual(row['country_code'], 'JP')
        self.assertEqual(row['country_name'], 'Japan')
        self.assertEqual(row['region_code_mode'], 'ISO')

    def test_remote_configuration_payload_is_valid_python(self):
        tree = ast.parse(Path(remote.__file__).read_text(encoding="utf-8"))
        script_node = next(node for node in ast.walk(tree)
                           if isinstance(node, ast.Assign)
                           and any(isinstance(t, ast.Name) and t.id == "script" for t in node.targets))
        remote_script = ast.literal_eval(script_node.value)
        compile(remote_script, "remote-device-config.py", "exec")
        self.assertIn("hostnamectl", remote_script)
        self.assertIn("edge.conf", remote_script)
        with tempfile.TemporaryDirectory() as tmp:
            conf = Path(tmp) / "edge.conf"
            conf.write_text("-c=community\n-a 10.100.10.9/24\n-l 7654\n", encoding="utf-8")
            output = io.StringIO()
            fake_run = Mock(return_value=subprocess.CompletedProcess([], 0, '', ''))
            with patch("subprocess.check_output", side_effect=["old-host\n", "JP-120\n"]) as mocked_check:
                with patch("subprocess.run", fake_run):
                    with contextlib.redirect_stdout(output):
                        import sys
                        old_argv = sys.argv
                        try:
                            sys.argv = ["remote-config", "JP-120", "10.100.10.120/24", str(conf)]
                            exec(remote_script, {"__name__": "__main__"})
                        finally:
                            sys.argv = old_argv
            updated = conf.read_text(encoding="utf-8")
            self.assertIn("-a 10.100.10.120/24", updated)
            self.assertIn("-c=community", updated)
            self.assertIn("-l 7654", updated)
            self.assertTrue(list(Path(tmp).glob("edge.conf.dls-*.bak")))
            self.assertIn('previous_hostname', output.getvalue())

    def test_remote_rollback_restores_edge_conf_and_hostname(self):
        tree = ast.parse(Path(remote.__file__).read_text(encoding="utf-8"))
        scripts = [node.value.value for node in ast.walk(tree)
                   if isinstance(node, ast.Assign)
                   and any(isinstance(t, ast.Name) and t.id == "script" for t in node.targets)
                   and isinstance(node.value, ast.Constant) and isinstance(node.value.value, str)]
        rollback_script = next(x for x in scripts if "REMOTE_CONFIGURATION_ROLLED_BACK" in x)
        compile(rollback_script, "remote-device-rollback.py", "exec")
        with tempfile.TemporaryDirectory() as tmp:
            conf = Path(tmp) / "edge.conf"
            backup = Path(str(conf) + ".dls-20261106T054051Z.bak")
            conf.write_text("-a 10.100.10.133/24\n", encoding="utf-8")
            backup.write_text("-a 10.100.10.9/24\n", encoding="utf-8")
            fake_run = Mock(return_value=subprocess.CompletedProcess([], 0, '', ''))
            with patch("subprocess.run", fake_run), patch("subprocess.check_output", return_value="old-host\n"):
                import sys
                old_argv = sys.argv
                try:
                    sys.argv = ["remote-rollback", str(backup), "old-host", str(conf)]
                    exec(rollback_script, {"__name__": "__main__"})
                finally:
                    sys.argv = old_argv
            self.assertEqual(conf.read_text(encoding="utf-8"), "-a 10.100.10.9/24\n")
            fake_run.assert_called_once()

    def test_region_code_mode_is_persisted_for_custom_prefix(self):
        custom = dict(STATE)
        custom.update(HOSTNAME='LS-133', N2N_IP='10.100.10.133/24')
        self.register(custom, allow_custom_country=True, region_code_mode='CUSTOM')
        shown = self.store.show_production_device(custom['DEVICE_SERIAL'])
        self.assertEqual(shown['country_code'], 'LS')
        self.assertEqual(shown['region_code_mode'], 'CUSTOM')
        self.assertEqual(shown['n2n_ip'], '10.100.10.133/24')

    def test_conflict_precheck_reports_hostname_and_reserved_ip(self):
        self.register()
        conflicts = self.store.check_registration_conflicts(
            'B1B2C3D4E5', 'JP-120', '10.100.10.120/24')
        self.assertEqual(len(conflicts), 2)

    def test_barcode_prompt_rejects_wrong_length_immediately(self):
        with patch('builtins.input', side_effect=['92021090082', '9202109008']):
            self.assertEqual(interactive._ask_barcode(self.store, {}), '9202109008')

    def test_barcode_prompt_defaults_to_last_success_plus_one(self):
        with patch('builtins.input', return_value=''):
            self.assertEqual(interactive._ask_barcode(self.store, {'last_barcode': '9202109008'}), '9202109009')

    def test_region_prompt_uses_last_valid_code_and_next_number(self):
        with patch('builtins.input', side_effect=['', '', '']):
            result = interactive._ask_region_and_number(
                self.store,
                {'region_code_mode': 'CUSTOM', 'region_code': 'LS', 'last_device_number': 132},
                dict(STATE))
        self.assertEqual(result, ('CUSTOM', 'LS', 133, 'LS-133', '10.100.10.133/24'))

    def test_submenu_zero_returns_to_main_menu_without_starting_operation(self):
        cases = [
            ['1', '0', '0'],
            ['7', '0', '0'],
            ['8', '0', '0'],
        ]
        for answers in cases:
            with self.subTest(menu=answers[0]):
                output = io.StringIO()
                with patch('builtins.input', side_effect=answers) as mocked_input:
                    with contextlib.redirect_stdout(output):
                        self.assertEqual(interactive.run_menu(Path(self.tmp.name)), 0)
                prompts = [call.args[0] for call in mocked_input.call_args_list]
                self.assertTrue(any('0=返回主菜单' in prompt for prompt in prompts))
                self.assertEqual(len(prompts), 3)

    def test_country_table_seeded(self):
        with self.store.connect() as con:
            row = con.execute("SELECT name_en FROM countries WHERE alpha2='JP'").fetchone()
        self.assertEqual(row["name_en"], "Japan")

    def test_hostname_mapping(self):
        self.assertEqual(parse_hostname_ip("JP-120"), "10.100.10.120/24")
        self.assertEqual(parse_hostname_ip("US-254"), "10.100.10.254/24")
        for bad in ("JP", "JP-0", "JP-255", "JP-256", "XX-120", "abc-120"):
            with self.assertRaises(ValueError):
                parse_hostname_ip(bad)
        self.assertEqual(parse_hostname_ip("ZH-231", allow_custom_country=True),
                         "10.100.10.231/24")

    def test_auto_barcode_and_idempotent_registration(self):
        first = self.register(manufacturer="制造商", product_model="RK3588终端",
                              product_series="LS", material_code="MAT-001",
                              production_date="2026-11-05")
        self.assertEqual(first["barcode"], "0000000001")
        self.assertEqual(first["n2n_ip"], "10.100.10.120/24")
        listed = self.store.list_production_devices()
        self.assertEqual(listed[0]["country_code"], "JP")
        self.assertEqual(listed[0]["country_name"], "Japan")
        second = self.register()
        self.assertEqual(second["result"], "ALREADY_REGISTERED")
        self.assertEqual(second["barcode"], first["barcode"])
        shown = self.store.show_production_device(STATE["DEVICE_SERIAL"])
        self.assertEqual(shown["manufacturer"], "制造商")
        self.assertEqual(shown["production_date"], "2026-11-05")
        self.assertTrue(self.store.audit_verify()["valid"])

    def test_custom_barcode_and_collision(self):
        result = self.register(barcode="1234567890")
        self.assertEqual(result["barcode"], "1234567890")
        other = dict(STATE)
        other.update(DEVICE_SERIAL="B1B2C3D4E5", FINGERPRINT="b" * 64, HOSTNAME="JP-121", N2N_IP="10.100.10.121/24")
        with self.assertRaises(ValueError):
            self.register(other, barcode="1234567890")

    def test_ip_collision(self):
        self.register()
        other = dict(STATE)
        other.update(DEVICE_SERIAL="B1B2C3D4E5", FINGERPRINT="b" * 64,
                     HOSTNAME="CN-120", N2N_IP="10.100.10.120/24")
        with self.assertRaises(ValueError):
            self.register(other)

    def test_hostname_change_requires_confirmation_and_retires_old_ip(self):
        self.register()
        changed = dict(STATE)
        changed["HOSTNAME"] = "JP-121"
        changed["N2N_IP"] = "10.100.10.121/24"
        with self.assertRaises(ValueError):
            self.register(changed)
        result = self.register(changed, confirm_hostname_change=True)
        self.assertEqual(result["n2n_ip"], "10.100.10.121/24")
        with self.store.connect() as con:
            old = con.execute("SELECT status FROM ip_registry WHERE ip_cidr='10.100.10.120/24'").fetchone()
        self.assertEqual(old["status"], "RETIRED")
        replacement = dict(STATE)
        replacement.update(DEVICE_SERIAL="C1B2C3D4E5", FINGERPRINT="c" * 64,
                           HOSTNAME="CN-120", N2N_IP="10.100.10.120/24")
        with self.assertRaises(ValueError):
            self.register(replacement)

    def test_product_fields_are_independently_optional(self):
        result = self.register(manufacturer="Maker", product_series="DT")
        self.assertEqual(result["result"], "PRODUCTION_DEVICE_REGISTERED")
        shown = self.store.show_production_device(STATE["DEVICE_SERIAL"])
        self.assertEqual(shown["manufacturer"], "Maker")
        self.assertEqual(shown["product_series"], "DT")
        self.assertEqual(shown["product_model"], "")
        self.assertEqual(shown["material_code"], "")

    def test_production_date_prompt_defaults_to_current_date_and_can_be_empty(self):
        with patch('license_server.interactive.date') as mocked_date:
            mocked_date.today.return_value.isoformat.return_value = '2026-11-06'
            with patch('builtins.input', side_effect=['', '', '', '', '']):
                fields = interactive._ask_product_fields(self.store, {'production_date': '2026-10-06'})
            self.assertEqual(fields['production_date'], '2026-11-06')
            with patch('builtins.input', side_effect=['', '', '', '', 'NONE']):
                fields = interactive._ask_product_fields(self.store, {})
            self.assertIsNone(fields['production_date'])

    def test_server_authorization_revocation_blocks_preflight(self):
        self.register()
        result = self.store.revoke_authorization(
            STATE['DEVICE_SERIAL'], STATE['FINGERPRINT'], 'unit-test', '测试撤销', '192.0.2.10')
        self.assertEqual(result['result'], 'AUTHORIZATION_REVOKED')
        preflight = self.store.preflight_device(dict(STATE))
        self.assertEqual(preflight['status'], 'AUTHORIZATION_REVOKED')
        self.assertEqual(preflight['authorization'], 'REVOKED')
        self.assertTrue(self.store.audit_verify()['valid'])
        again = self.store.revoke_authorization(
            STATE['DEVICE_SERIAL'], STATE['FINGERPRINT'], 'unit-test', '重复撤销', '192.0.2.10')
        self.assertEqual(again['result'], 'ALREADY_REVOKED')

    def test_production_date_can_be_stored_without_product_fields(self):
        self.register(production_date="2026-11-05")
        shown = self.store.show_production_device(STATE["DEVICE_SERIAL"])
        self.assertEqual(shown["production_date"], "2026-11-05")

    def test_custom_country_code_requires_explicit_opt_in(self):
        custom = dict(STATE)
        custom.update(HOSTNAME="ZH-231", N2N_IP="10.100.10.231/24")
        with self.assertRaises(ValueError):
            self.register(custom)
        result = self.store.register_ssh_device(
            custom, "192.0.2.10", "root", 22, None, "unit-test",
            allow_custom_country=True)
        self.assertEqual(result["hostname"], "ZH-231")
        self.assertEqual(result["n2n_ip"], "10.100.10.231/24")
        with self.store.connect() as con:
            row = con.execute("SELECT name_en FROM countries WHERE alpha2='ZH'").fetchone()
        self.assertEqual(row["name_en"], "Custom code (ZH)")

    def test_ssh_fetch_parses_existing_identity_state(self):
        state_text = "\n".join("{}={}".format(k, v) for k, v in STATE.items()
                                if k not in ("HOSTNAME", "N2N_IP"))
        stdout = (state_text + "\n__DLS_AUTH__NOT_FOUND\n__DLS_HOSTNAME__JP-120\n"
                  "__DLS_OS__NAME=Ubuntu\n__DLS_ARCH__aarch64\n"
                  "__DLS_N2N_BIN__/usr/sbin/edge\n__DLS_N2N_SERVICE__active\n"
                  "__DLS_EDGE_CONF__/etc/n2n/edge.conf\n"
                  "__DLS_EDGE_IP__10.100.10.120/24\n"
                  "__DLS_N2N_IFACE_IPS__10.100.10.120/24\n")
        with patch("license_server.ssh.subprocess.run", return_value=SimpleNamespace(
                returncode=0, stdout=stdout, stderr="")) as mocked:
            result = fetch_device_over_ssh("192.0.2.10", "root", 22)
        self.assertEqual(result["DEVICE_SERIAL"], "A1B2C3D4E5")
        self.assertEqual(result["N2N_IP"], "10.100.10.120/24")
        self.assertTrue(result['N2N_INSTALLED'])
        self.assertEqual(result['N2N_SERVICE'], 'active')
        self.assertEqual(result['EDGE_CONFIG_IP'], '10.100.10.120/24')
        self.assertEqual(result['N2N_INTERFACE_IPS'], '10.100.10.120/24')
        command = mocked.call_args[0][0]
        self.assertIn("StrictHostKeyChecking=yes", command)
        self.assertNotIn("-i", command)  # automatic OpenSSH identity discovery
        self.assertEqual(mocked.call_args.kwargs["env"]["HOME"], str(Path.home()))
        remote_command = mocked.call_args[0][0][-1]
        self.assertIn(r"\n__DLS_HOSTNAME__%s\n", remote_command)

    def test_ssh_authorization_archive_encodes_remote_script(self):
        client = Mock()
        stdout = Mock()
        stdout.read.return_value = b'{"result":"REVOCATION_EVIDENCE_RECORDED","revocation_record_path":"/var/lib/rk3588-device-id/history/revoked-authorization/revocation-D3C2C45746-test.json","authorization_file":"PRESENT_RETAINED","authorization_path":"/var/lib/rk3588-device-id/authorization.json"}\n'
        stdout.channel.recv_exit_status.return_value = 0
        stderr = Mock()
        stderr.read.return_value = b''
        client.exec_command.return_value = (None, stdout, stderr)
        fake_paramiko = SimpleNamespace(
            SSHClient=Mock(return_value=client),
            RejectPolicy=Mock(return_value=object()),
        )
        with patch.dict("sys.modules", {"paramiko": fake_paramiko}):
            result = archive_device_authorization("192.0.2.10", "root", 22, password="test")
        self.assertEqual(result["result"], "REVOCATION_EVIDENCE_RECORDED")
        self.assertEqual(result['authorization_file'], 'PRESENT_RETAINED')
        command = client.exec_command.call_args.args[0]
        self.assertIn("base64.b64decode", command)
        self.assertIn("authorization.json", command)
        self.assertIn("PRESENT_RETAINED", command)
        self.assertNotIn("os.replace(src,dst)", command)


    def test_revoked_device_can_retry_archive_without_duplicate_server_revocation(self):
        store = Mock()
        store.preflight_device.return_value = {
            "status": "AUTHORIZATION_REVOKED", "registration": "BLOCKED",
            "authorization": "REVOKED", "revoked_at": "2026-11-06T06:34:29Z"
        }
        state = {
            "DEVICE_SERIAL": "D3C2C45746", "FINGERPRINT": "d" * 64,
            "HOSTNAME": "LS-132", "AUTHORIZATION_STATUS": "PRESENT_UNVERIFIED"
        }
        archive_result = {"result": "REVOCATION_EVIDENCE_RECORDED",
                          "revocation_record_path": "/var/lib/rk3588-device-id/history/revoked-authorization/revocation-D3C2C45746-test.json",
                          "authorization_file": "PRESENT_RETAINED"}
        answers = iter(["1", "2", "192.0.2.10", "", "", "1", "y", "0"])
        with patch("license_server.interactive.LicenseStore", return_value=store), \
             patch("license_server.interactive.fetch_device_over_ssh", return_value=state), \
             patch("license_server.ssh.ensure_hosts_entry_over_ssh", return_value={"result":"HOSTS_ENTRY_PRESENT"}), \
             patch("license_server.interactive.getpass.getpass", return_value="test-password"), \
             patch("license_server.interactive._show"), \
             patch("license_server.ssh.archive_device_authorization", return_value=archive_result) as archive, \
             patch("builtins.input", side_effect=lambda _prompt="": next(answers)):
            interactive.run_menu(Path("/tmp/dls-test"))
        store.revoke_authorization.assert_not_called()
        archive.assert_called_once()
        store.update_revocation_archive.assert_called_once_with("D3C2C45746", archive_result["revocation_record_path"])

    def test_interactive_reauthorization_issues_and_delivers_license(self):
        store = Mock()
        store.preflight_device.return_value = {
            "status": "AUTHORIZATION_REVOKED", "registration": "BLOCKED",
            "authorization": "REVOKED", "revoked_at": "2026-11-06T06:34:29Z"
        }
        state = {"DEVICE_SERIAL":"D3C2C45746", "FINGERPRINT":"d" * 64,
                 "HOSTNAME":"LS-132", "AUTHORIZATION_STATUS":"NOT_FOUND"}
        issued = {"result":"AUTHORIZATION_ISSUED", "license":{"payload":{"schema":"DLS-AUTHORIZATION-V1"},"signature":"abc"}}
        remote_result = {"result":"AUTHORIZATION_INSTALLED", "authorization_path":"/var/lib/rk3588-device-id/authorization.json"}
        answers = iter(["1", "3", "192.0.2.10", "", "", "1", "y", "0"])
        with patch("license_server.interactive.LicenseStore", return_value=store), \
             patch("license_server.interactive.fetch_device_over_ssh", return_value=state), \
             patch("license_server.ssh.ensure_hosts_entry_over_ssh", return_value={"result":"HOSTS_ENTRY_PRESENT"}), \
             patch("license_server.interactive.getpass.getpass", return_value="test-password"), \
             patch("license_server.interactive._show"), \
             patch("license_server.interactive._enroll_and_prove_device_key", return_value={"proof_of_possession": {"result":"DEVICE_CHALLENGE_VERIFIED"}}) as enroll, \
             patch.object(store, "issue_reauthorization", return_value=issued) as issue, \
             patch("license_server.ssh.install_device_authorization", return_value=remote_result) as install, \
             patch("license_server.interactive._verify_device_license", return_value={"authorization_status":{"result":"DEVICE_AUTHORIZATION_VERIFIED"}}) as verify, \
             patch("builtins.input", side_effect=lambda _prompt="": next(answers)):
            interactive.run_menu(Path("/tmp/dls-test"))
        enroll.assert_called_once()
        issue.assert_called_once_with("D3C2C45746", "d" * 64, "root")
        install.assert_called_once()
        store.mark_authorization_delivered.assert_called_once_with("D3C2C45746")
        verify.assert_called_once()

    def test_reauthorization_signs_license_and_supersedes_old_revocation(self):
        import base64
        from cryptography.hazmat.primitives import serialization
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
        self.register()
        self.store.server_keygen()
        self.store.revoke_authorization(STATE["DEVICE_SERIAL"], STATE["FINGERPRINT"],
                                        "admin", "maintenance", "192.0.2.10")
        device_key = Ed25519PrivateKey.generate()
        device_public = device_key.public_key().public_bytes(
            serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo).decode("ascii")
        self.store.register_device_public_key(STATE["DEVICE_SERIAL"], STATE["FINGERPRINT"],
                                              device_public, "admin")
        issued = self.store.issue_reauthorization(STATE["DEVICE_SERIAL"], STATE["FINGERPRINT"], "admin")
        self.assertEqual(issued["result"], "AUTHORIZATION_ISSUED")
        self.store.load_server_public().verify(
            base64.b64decode(issued["license"]["signature"]),
            canonical_json(issued["license"]["payload"]))
        preflight = self.store.preflight_device(dict(STATE))
        self.assertEqual(preflight["status"], "REAUTHORIZED_PENDING_DEVICE_VERIFICATION")
        self.assertEqual(preflight["authorization"], "SIGNED_PENDING_DEVICE_VERIFICATION")
        retry = self.store.issue_reauthorization(STATE["DEVICE_SERIAL"], STATE["FINGERPRINT"], "admin")
        self.assertEqual(retry["result"], "REAUTHORIZATION_ALREADY_ISSUED")
        self.assertEqual(retry["license_id"], issued["license_id"])
        self.store.mark_authorization_delivered(STATE["DEVICE_SERIAL"])
        self.assertEqual(self.store.preflight_device(dict(STATE))["delivery_status"], "DELIVERED")
        challenge = self.store.create_device_challenge(STATE["DEVICE_SERIAL"], STATE["FINGERPRINT"], "AUTHORIZATION")
        response = {"challenge_id": challenge["challenge_id"], "serial": challenge["serial"],
                    "fingerprint": challenge["fingerprint"], "nonce": challenge["nonce"],
                    "signature": base64.b64encode(device_key.sign(canonical_json(challenge))).decode("ascii")}
        proof = self.store.verify_device_challenge(challenge, response)
        self.store.mark_authorization_verified(STATE["DEVICE_SERIAL"], proof["device_key_id"])
        self.assertEqual(self.store.preflight_device(dict(STATE))["status"], "AUTHORIZED")
        with self.assertRaisesRegex(ValueError, "已使用"):
            self.store.verify_device_challenge(challenge, response)
        revoked_again = self.store.revoke_authorization(STATE["DEVICE_SERIAL"], STATE["FINGERPRINT"],
                                                        "admin", "second revocation", "192.0.2.10")
        self.assertEqual(revoked_again["result"], "AUTHORIZATION_REVOKED")
        self.assertEqual(self.store.preflight_device(dict(STATE))["status"], "AUTHORIZATION_REVOKED")

    def test_initial_authorization_requires_separately_enrolled_key_and_is_idempotent(self):
        import base64
        from cryptography.hazmat.primitives import serialization
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
        self.register()
        self.store.server_keygen()
        device_key = Ed25519PrivateKey.generate()
        device_public = device_key.public_key().public_bytes(
            serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo).decode("ascii")
        self.store.register_device_public_key(STATE["DEVICE_SERIAL"], STATE["FINGERPRINT"],
                                              device_public, "admin")
        issued = self.store.issue_initial_authorization(
            STATE["DEVICE_SERIAL"], STATE["FINGERPRINT"], "admin")
        self.assertEqual(issued["result"], "AUTHORIZATION_ISSUED")
        self.store.load_server_public().verify(
            base64.b64decode(issued["license"]["signature"]),
            canonical_json(issued["license"]["payload"]))
        self.assertEqual(issued["license"]["payload"]["serial"], STATE["DEVICE_SERIAL"])
        self.assertEqual(issued["license"]["payload"]["device_verification"], "DEVICE_AGENT_ED25519_V1")
        retry = self.store.issue_initial_authorization(
            STATE["DEVICE_SERIAL"], STATE["FINGERPRINT"], "admin")
        self.assertEqual(retry["result"], "INITIAL_AUTHORIZATION_ALREADY_ISSUED")
        self.assertEqual(retry["license_id"], issued["license_id"])
        self.assertEqual(self.store.preflight_device(dict(STATE))["status"],
                         "REGISTERED_PENDING_AUTH_VERIFICATION")
        self.store.mark_authorization_delivered(STATE["DEVICE_SERIAL"])
        challenge = self.store.create_device_challenge(
            STATE["DEVICE_SERIAL"], STATE["FINGERPRINT"], "AUTHORIZATION")
        response = {"challenge_id": challenge["challenge_id"], "serial": challenge["serial"],
                    "fingerprint": challenge["fingerprint"], "nonce": challenge["nonce"],
                    "signature": base64.b64encode(device_key.sign(canonical_json(challenge))).decode("ascii")}
        proof = self.store.verify_device_challenge(challenge, response)
        verified = self.store.mark_authorization_verified(STATE["DEVICE_SERIAL"], proof["device_key_id"])
        self.assertEqual(verified["result"], "DEVICE_AUTHORIZATION_VERIFIED")
        self.assertEqual(self.store.preflight_device(dict(STATE))["status"], "AUTHORIZED")
        self.assertTrue(self.store.audit_verify()["valid"])

    def test_initial_authorization_refuses_missing_key_or_revoked_device(self):
        self.register()
        self.store.server_keygen()
        with self.assertRaisesRegex(ValueError, "设备 Ed25519 公钥尚未独立登记"):
            self.store.issue_initial_authorization(STATE["DEVICE_SERIAL"], STATE["FINGERPRINT"], "admin")
        device_key = __import__("cryptography.hazmat.primitives.asymmetric.ed25519", fromlist=["Ed25519PrivateKey"]).Ed25519PrivateKey.generate()
        from cryptography.hazmat.primitives import serialization
        public_pem = device_key.public_key().public_bytes(
            serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo).decode("ascii")
        self.store.register_device_public_key(STATE["DEVICE_SERIAL"], STATE["FINGERPRINT"], public_pem, "admin")
        self.store.revoke_authorization(STATE["DEVICE_SERIAL"], STATE["FINGERPRINT"],
                                        "admin", "test", "192.0.2.10")
        with self.assertRaisesRegex(ValueError, "存在授权撤销记录"):
            self.store.issue_initial_authorization(STATE["DEVICE_SERIAL"], STATE["FINGERPRINT"], "admin")

    def test_interactive_initial_authorization_reuses_registered_device_key(self):
        store = Mock()
        store.preflight_device.return_value = {
            "status": "REGISTERED_PENDING_AUTH_VERIFICATION",
            "registration": "ALREADY_REGISTERED",
            "authorization": "NOT_VERIFIABLE_IN_2_4_0_BASELINE"}
        store.get_device_public_key.return_value = {
            "status": "ACTIVE", "fingerprint": "a" * 64, "public_key_id": "0123456789abcdef"}
        state = dict(STATE)
        issued = {"result": "AUTHORIZATION_ISSUED",
                  "license": {"payload": {"schema": "DLS-AUTHORIZATION-V1"}, "signature": "sig"}}
        remote_result = {"result": "AUTHORIZATION_INSTALLED"}
        answers = iter(["1", "5", "192.0.2.10", "", "", "1", "y", "0"])
        with patch("license_server.interactive.LicenseStore", return_value=store), \
             patch("license_server.interactive.fetch_device_over_ssh", return_value=state), \
             patch("license_server.ssh.ensure_hosts_entry_over_ssh", return_value={"result": "HOSTS_ENTRY_PRESENT"}), \
             patch("license_server.interactive.getpass.getpass", return_value="test-password"), \
             patch("license_server.interactive._show"), \
             patch("license_server.interactive._enroll_and_prove_device_key") as enroll, \
             patch.object(store, "issue_initial_authorization", return_value=issued) as issue, \
             patch("license_server.ssh.install_device_authorization", return_value=remote_result) as install, \
             patch.object(store, "mark_authorization_delivered", return_value={"result": "AUTHORIZATION_DELIVERED"}) as delivered, \
             patch("license_server.interactive._verify_device_license",
                   return_value={"authorization_status": {"result": "DEVICE_AUTHORIZATION_VERIFIED"}}) as verify, \
             patch("builtins.input", side_effect=lambda _prompt="": next(answers)):
            interactive.run_menu(Path("/tmp/dls-test"))
        store.get_device_public_key.assert_called_once_with(STATE["DEVICE_SERIAL"])
        enroll.assert_not_called()
        issue.assert_called_once_with(STATE["DEVICE_SERIAL"], STATE["FINGERPRINT"], "root")
        install.assert_called_once()
        delivered.assert_called_once_with(STATE["DEVICE_SERIAL"])
        verify.assert_called_once()

    def test_install_authorization_remote_script_preserves_existing_json(self):
        import ast
        import inspect
        from license_server.ssh import install_device_authorization
        tree = ast.parse(inspect.getsource(install_device_authorization))
        node = next(n for n in ast.walk(tree) if isinstance(n, ast.Assign)
                    and any(isinstance(t, ast.Name) and t.id == "script" for t in n.targets))
        script = ast.literal_eval(node.value)
        compile(script, "remote-authorization-install.py", "exec")
        self.assertIn("authorization.json", script)
        self.assertIn("history','authorization", script)
        self.assertIn("shutil.copy2(src,hist)", script)
        self.assertIn("signature_verification", script)

        client = Mock(); stdout = Mock()
        stdout.read.return_value = b'{"result":"AUTHORIZATION_INSTALLED"}\n'
        stdout.channel.recv_exit_status.return_value = 0
        stderr = Mock(); stderr.read.return_value = b''
        client.exec_command.return_value = (None, stdout, stderr)
        fake_paramiko = SimpleNamespace(SSHClient=Mock(return_value=client), RejectPolicy=Mock(return_value=object()))
        authorization = {"payload":{"schema":"DLS-AUTHORIZATION-V1","license_id":"test-id"},"signature":"abc"}
        with patch.dict("sys.modules", {"paramiko":fake_paramiko}):
            result = install_device_authorization("192.0.2.10", "root", 22, authorization, password="test")
        self.assertEqual(result["result"], "AUTHORIZATION_INSTALLED")
        self.assertIn("python3 -c", client.exec_command.call_args.args[0])

    def test_hosts_maintenance_script_is_valid_and_backup_first(self):
        import ast
        import contextlib
        import inspect
        import io
        from license_server.ssh import ensure_hosts_entry_over_ssh
        tree = ast.parse(inspect.getsource(ensure_hosts_entry_over_ssh))
        node = next(n for n in ast.walk(tree) if isinstance(n, ast.Assign)
                    and any(isinstance(t, ast.Name) and t.id == "script" for t in n.targets))
        script = ast.literal_eval(node.value)
        compile(script, "remote-hosts-maintenance.py", "exec")
        self.assertIn("shutil.copy2(path,backup)", script)
        self.assertIn("127.0.1.1", script)
        self.assertIn("HOSTNAME_MISMATCH", script)
        self.assertNotIn("hostnamectl set-hostname", script)
        with tempfile.TemporaryDirectory() as tmp:
            hosts = Path(tmp) / "hosts"
            hostname_file = Path(tmp) / "hostname"
            hosts.write_text("127.0.0.1 localhost\n127.0.1.1 teamhd\n", encoding="utf-8")
            hostname_file.write_text("LS-132\n", encoding="utf-8")
            local_script = script.replace("hostname=subprocess.check_output(['hostname','-s']", "hostname=subprocess.check_output(['printf','LS-132']")
            local_script = local_script.replace("'/etc/hostname'", repr(str(hostname_file)))
            local_script = local_script.replace("path='/etc/hosts'", "path=" + repr(str(hosts)))
            local_script = local_script.replace("dir='/etc'", "dir=" + repr(tmp))
            local_script = local_script.replace("os.open('/etc',os.O_RDONLY)", "os.open(" + repr(tmp) + ",os.O_RDONLY)")
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                exec(local_script, {"__name__":"__main__"})
            self.assertIn("127.0.1.1 teamhd LS-132", hosts.read_text(encoding="utf-8"))
            self.assertEqual(len(list(Path(tmp).glob("hosts.dls-*.bak"))), 1)
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                try:
                    exec(local_script, {"__name__":"__main__"})
                except SystemExit as exc:
                    self.assertEqual(exc.code, 0)
            self.assertIn("HOSTS_ENTRY_PRESENT", output.getvalue())
            self.assertEqual(len(list(Path(tmp).glob("hosts.dls-*.bak"))), 1)

    def test_preflight_new_device_is_not_authorized(self):
        state = dict(STATE)
        result = self.store.preflight_device(state)
        self.assertEqual(result["status"], "NOT_REGISTERED")
        self.assertEqual(result["authorization"], "NOT_AUTHORIZED")

    def test_2_1_database_migration_preserves_existing_device_table(self):
        old_root = Path(self.tmp.name) / "old-install"
        db = old_root / "data" / "license.sqlite3"
        db.parent.mkdir(parents=True, exist_ok=True)
        con = sqlite3.connect(str(db))
        con.executescript("""
            CREATE TABLE devices (
                serial TEXT PRIMARY KEY, fingerprint TEXT NOT NULL,
                public_key_pem TEXT NOT NULL, public_key_id TEXT NOT NULL,
                status TEXT NOT NULL, registered_at TEXT NOT NULL,
                updated_at TEXT NOT NULL, metadata_json TEXT NOT NULL
            );
            CREATE TABLE audit (
                id INTEGER PRIMARY KEY AUTOINCREMENT, event_id TEXT NOT NULL UNIQUE,
                event_type TEXT NOT NULL, occurred_at TEXT NOT NULL, actor TEXT NOT NULL,
                subject TEXT NOT NULL, payload_json TEXT NOT NULL,
                previous_hash TEXT NOT NULL, event_hash TEXT NOT NULL UNIQUE
            );
            INSERT INTO devices VALUES(
                'A1B2C3D4E5', 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
                'PUBLIC KEY', 'keyid', 'ACTIVE', '2026-11-01T00:00:00Z',
                '2026-11-01T00:00:00Z', '{}'
            );
        """)
        con.commit()
        con.close()
        migrated = LicenseStore(old_root)
        devices = migrated.list_devices()
        self.assertEqual(len(devices), 1)
        self.assertEqual(devices[0]["serial"], "A1B2C3D4E5")
        self.assertEqual(migrated.list_production_devices(), [])


    def test_management_remote_scripts_are_valid_and_enforce_safe_scope(self):
        from unittest.mock import patch
        from license_server import remote
        with patch('license_server.ssh._exec_remote_python', return_value={'result':'OK'}) as execute:
            remote.inspect_device_management('192.0.2.10', 'root', 22, '/etc/n2n/edge.conf')
            inspect_script = execute.call_args.args[3]
            compile(inspect_script, 'management-inspect.py', 'exec')
            self.assertIn('timedatectl', inspect_script)
            self.assertIn('systemctl', inspect_script)
            self.assertIn('base64.b64decode', inspect_script)
            self.assertIn('L2V0Yy9uMm4vZWRnZS5jb25m', inspect_script)
            self.assertNotIn('__DLS_EDGE_CONF_B64__', inspect_script)

            remote.configure_device_management('192.0.2.10', 'root', 22,
                timezone='Asia/Tokyo', boot_target='multi-user.target',
                n2n_ip='10.100.10.132/24', edge_conf='/etc/n2n/edge.conf')
            configure_script = execute.call_args.args[3]
            compile(configure_script, 'management-configure.py', 'exec')
            self.assertIn('list-timezones', configure_script)
            self.assertIn('set-default', configure_script)
            self.assertIn('edge.conf', configure_script)
            self.assertIn('n2n_service_restarted', configure_script)
            self.assertNotIn('__DLS_CONFIG_B64__', configure_script)

            remote.manage_device_software('192.0.2.10', 'root', 22, 'install',
                ['neofetch', 'tcpdump', 'traceroute', 'arping'])
            software_script = execute.call_args.args[3]
            compile(software_script, 'management-software.py', 'exec')
            for package_manager in ('apt-get', 'dnf', 'yum', 'zypper', 'apk'):
                self.assertIn(package_manager, software_script)
            import re, base64, json
            payload_match = re.search(r"base64\.b64decode\('([^']+)'\)", software_script)
            self.assertIsNotNone(payload_match)
            payload = json.loads(base64.b64decode(payload_match.group(1)).decode('utf-8'))
            arping = next(item for item in payload['catalog'] if item['id'] == 'arping')
            self.assertEqual(arping['packages']['apt'], 'iputils-arping')
            self.assertIn('共享软件包提供', software_script)
            self.assertNotIn('__DLS_SOFTWARE_B64__', software_script)

    def test_menu7_remote_configuration_updates_timezone_target_and_n2n_with_backup(self):
        import ast
        import contextlib
        import io
        import json
        import subprocess
        from unittest.mock import patch
        from license_server import remote
        with tempfile.TemporaryDirectory() as tmp:
            conf = Path(tmp) / 'edge.conf'
            conf.write_text('-c=community\n-a 10.100.10.9/24\n-l 7654\n', encoding='utf-8')
            with patch('license_server.ssh._exec_remote_python') as execute:
                remote.configure_device_management('192.0.2.10', 'root', 22,
                    timezone='Asia/Tokyo', boot_target='multi-user.target',
                    n2n_ip='10.100.10.120/24', edge_conf=str(conf))
            script = execute.call_args.args[3]
            compile(script, 'menu7-configure.py', 'exec')
            calls = []
            current = {'timezone': 'UTC', 'target': 'graphical.target'}
            def fake_run(args, **kwargs):
                calls.append(args)
                if args[:2] == ['timedatectl', 'set-timezone']:
                    current['timezone'] = args[2]
                if args[:2] == ['systemctl', 'set-default']:
                    current['target'] = args[2]
                if args[:2] == ['timedatectl', 'list-timezones']:
                    return subprocess.CompletedProcess(args, 0, 'UTC\nAsia/Tokyo\n', '')
                if args[:2] == ['timedatectl', 'show']:
                    return subprocess.CompletedProcess(args, 0, current['timezone'] + '\n', '')
                if args[:2] == ['systemctl', 'list-unit-files']:
                    return subprocess.CompletedProcess(args, 0, 'multi-user.target enabled\n', '')
                if args[:2] == ['systemctl', 'get-default']:
                    return subprocess.CompletedProcess(args, 0, current['target'] + '\n', '')
                return subprocess.CompletedProcess(args, 0, '', '')
            output = io.StringIO()
            with patch('shutil.which', side_effect=lambda name: '/usr/bin/' + name), \
                 patch('subprocess.run', side_effect=fake_run), \
                 contextlib.redirect_stdout(output):
                exec(script, {'__name__': '__main__'})
            result = json.loads(output.getvalue().strip().splitlines()[-1])
            self.assertEqual(result['result'], 'DEVICE_MANAGEMENT_CONFIGURED')
            self.assertEqual(result['previous_timezone'], 'UTC')
            self.assertEqual(result['previous_boot_target'], 'graphical.target')
            self.assertIn('-a 10.100.10.120/24', conf.read_text(encoding='utf-8'))
            self.assertTrue(Path(result['backup']).is_file())
            self.assertIn(['timedatectl', 'set-timezone', 'Asia/Tokyo'], calls)
            self.assertIn(['systemctl', 'set-default', 'multi-user.target'], calls)
            self.assertFalse(any('restart' in arg for call in calls for arg in call))

    def test_menu8_apt_package_mapping_and_shared_arping_uninstall_guard(self):
        import contextlib
        import io
        import json
        import subprocess
        from unittest.mock import patch
        from license_server import remote
        with patch('license_server.ssh._exec_remote_python') as execute:
            remote.manage_device_software('192.0.2.10', 'root', 22, 'install', ['arping', 'tcpdump'])
        script = execute.call_args.args[3]
        compile(script, 'menu8-software.py', 'exec')
        calls = []
        def apt_which(name):
            return '/usr/bin/apt-get' if name == 'apt-get' else None
        def fake_run(args, **kwargs):
            calls.append(args)
            return subprocess.CompletedProcess(args, 0, 'installed', '')
        output = io.StringIO()
        with patch('shutil.which', side_effect=apt_which), patch('subprocess.run', side_effect=fake_run), contextlib.redirect_stdout(output):
            exec(script, {'__name__': '__main__'})
        result = json.loads(output.getvalue().strip().splitlines()[-1])
        self.assertEqual(result['result'], 'SOFTWARE_OPERATION_COMPLETED')
        self.assertEqual(calls[0][:4], ['apt-get', 'install', '-y', '--no-install-recommends'])
        self.assertIn('iputils-arping', calls[0])
        self.assertIn('tcpdump', calls[0])

        rpm_script = script.replace("'install'", "'remove'").replace("['arping', 'tcpdump']", "['arping']")
        # The request is embedded as base64; replace it by asking the public function again.
        with patch('license_server.ssh._exec_remote_python') as execute:
            remote.manage_device_software('192.0.2.10', 'root', 22, 'remove', ['arping'])
        rpm_script = execute.call_args.args[3]
        output = io.StringIO()
        with patch('shutil.which', side_effect=lambda name: '/usr/bin/dnf' if name == 'dnf' else None), \
             patch('subprocess.run') as run_mock, contextlib.redirect_stdout(output):
            with self.assertRaisesRegex(SystemExit, '拒绝卸载'):
                exec(rpm_script, {'__name__': '__main__'})
        run_mock.assert_not_called()

    def test_management_rejects_n2n_address_outside_global_pool(self):
        from license_server import remote
        with self.assertRaisesRegex(ValueError, '服务端分配池'):
            remote.configure_device_management('192.0.2.10', 'root', 22,
                n2n_ip='10.100.11.132/24', edge_conf='/etc/n2n/edge.conf')
        with self.assertRaisesRegex(ValueError, 'edge.conf'):
            remote.configure_device_management('192.0.2.10', 'root', 22,
                n2n_ip='10.100.10.132/24')

    def test_software_selection_is_generated_from_configured_catalog(self):
        catalog = interactive._load_software_catalog()
        self.assertEqual(interactive._parse_software_selection('1,2,4', catalog),
                         ['neofetch', 'tcpdump', 'arping'])
        self.assertEqual(interactive._parse_software_selection('2,2', catalog), ['tcpdump'])
        self.assertEqual(interactive._parse_software_selection('5', catalog), ['cron'])
        for invalid in ('', '0', '1;id', '6', 'tcpdump'):
            with self.assertRaises(ValueError):
                interactive._parse_software_selection(invalid, catalog)

    def test_cron_catalog_installs_package_and_reports_daemon_state(self):
        import contextlib
        import io
        import json
        import subprocess
        from unittest.mock import patch
        from license_server import remote
        with patch('license_server.ssh._exec_remote_python') as execute:
            remote.manage_device_software('192.0.2.10', 'root', 22, 'install', ['cron'])
        script = execute.call_args.args[3]
        compile(script, 'menu8-cron.py', 'exec')
        calls = []
        def which(name):
            return {'apt-get': '/usr/bin/apt-get', 'systemctl': '/usr/bin/systemctl',
                    'crontab': '/usr/bin/crontab', 'cron': '/usr/sbin/cron'}.get(name)
        def fake_run(args, **kwargs):
            calls.append(args)
            if args[:2] == ['systemctl', 'is-active']:
                return subprocess.CompletedProcess(args, 0, 'active\n', '')
            if args[:2] == ['systemctl', 'is-enabled']:
                return subprocess.CompletedProcess(args, 0, 'enabled\n', '')
            return subprocess.CompletedProcess(args, 0, 'installed', '')
        output = io.StringIO()
        with patch('shutil.which', side_effect=which), patch('subprocess.run', side_effect=fake_run), \
             contextlib.redirect_stdout(output):
            exec(script, {'__name__': '__main__'})
        result = json.loads(output.getvalue().strip().splitlines()[-1])
        self.assertEqual(calls[0][:5], ['apt-get', 'install', '-y', '--no-install-recommends', 'cron'])
        self.assertEqual(result['software']['cron']['service']['active'], 'active')
        self.assertEqual(result['software']['cron']['service']['enabled'], 'enabled')

    def test_software_catalog_can_be_extended_without_program_changes(self):
        import json
        with tempfile.TemporaryDirectory() as tmp:
            config_dir = Path(tmp)
            catalog = json.loads((Path(interactive.__file__).with_name('software_catalog.json')).read_text())
            catalog['software_catalog'].append({
                'id': 'custom-agent', 'name': '自定义代理', 'enabled': True,
                'packages': {'apt': 'custom-agent'}, 'binaries': {'default': ['custom-agent']},
                'uninstall_supported': True
            })
            (config_dir / 'software_catalog.json').write_text(json.dumps(catalog), encoding='utf-8')
            loaded = interactive._load_software_catalog(type('Store', (), {'config_dir': config_dir})())
            self.assertEqual(interactive._parse_software_selection('6', loaded), ['custom-agent'])

    def test_menu7_authorization_query_is_readonly_and_allows_pending_device(self):
        import json
        from unittest.mock import patch, Mock
        state = dict(STATE)
        state.update({
            'IDENTITY_SOURCE': 'STATE',
            'AUTHORIZATION_RAW': json.dumps({'payload': {
                'schema': 'DLS-AUTHORIZATION-V1',
                'license_id': 'license-123',
                'serial': STATE['DEVICE_SERIAL'],
                'fingerprint': STATE['FINGERPRINT'],
                'issued_at': '2026-11-06T10:00:00Z',
                'expires_at': None,
                'authorization_status': 'ACTIVE',
                'key_id': 'server-key-id',
                'signature_algorithm': 'Ed25519',
            }, 'signature': 'not-displayed'}),
        })
        store = Mock()
        store.preflight_device.return_value = {
            'status': 'REGISTERED_PENDING_AUTH_VERIFICATION',
            'authorization': 'SIGNED_PENDING_DEVICE_VERIFICATION',
        }
        store.show_production_device.return_value = {'hostname': 'JP-120'}
        agent_result = {'result': 'AUTHORIZATION_VALID', 'license_id': 'license-123'}
        output = io.StringIO()
        with patch('builtins.input', side_effect=['192.0.2.10', '22', 'root', '2', '']), \
             patch.object(interactive, 'fetch_device_over_ssh', return_value=state), \
             patch('license_server.ssh.run_device_agent_over_ssh', return_value=agent_result) as verify, \
             contextlib.redirect_stdout(output):
            interactive._query_device_authorization(store)
        rendered = json.loads(output.getvalue().split('\n', 1)[1])
        self.assertEqual(rendered['query_mode'], 'READ_ONLY')
        self.assertEqual(rendered['server_authorization_cross_check']['status'],
                         'REGISTERED_PENDING_AUTH_VERIFICATION')
        self.assertEqual(rendered['device_signature_verification'], agent_result)
        self.assertEqual(rendered['device_local_authorization']['license_id'], 'license-123')
        self.assertNotIn('not-displayed', output.getvalue())
        verify.assert_called_once()
        store.preflight_device.assert_called_once_with(state)
        store.show_production_device.assert_called_once_with(STATE['DEVICE_SERIAL'])
        self.assertEqual(len(store.mock_calls), 2)

    def test_management_menu_paths_require_authorized_device_proof(self):
        source = Path(interactive.__file__).read_text(encoding='utf-8')
        self.assertIn("elif choice == '7':", source)
        self.assertIn("elif choice == '8':", source)
        self.assertIn("_authorized_management_connection(store", source)
        helper = source.split('def _authorized_management_connection', 1)[1].split('def _parse_software_selection', 1)[0]
        self.assertIn("preflight.get('status') != 'AUTHORIZED'", helper)
        self.assertIn('_verify_device_license(', helper)
        self.assertIn("production.get('fingerprint')", helper)


class DeviceAgentTests(unittest.TestCase):
    def test_device_agent_readonly_fallback_matches_ssh_preflight_fingerprint(self):
        import json
        import subprocess
        from license_server.device_agent import read_state
        from license_server.ssh import _REMOTE_READONLY
        with tempfile.TemporaryDirectory() as tmp:
            missing_state = Path(tmp) / 'identity.state'
            local_agent_state = read_state(str(missing_state))
            completed = subprocess.run(['bash', '-c', _REMOTE_READONLY],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, check=True)
            ssh_state = json.loads(completed.stdout.strip().splitlines()[-1])
            self.assertEqual(local_agent_state['DEVICE_SERIAL'], ssh_state['DEVICE_SERIAL'])
            self.assertEqual(local_agent_state['FINGERPRINT'], ssh_state['FINGERPRINT'])
            self.assertEqual(local_agent_state['IDENTITY_SOURCE'], 'SSH_READONLY_V1')

    def test_device_agent_verifies_server_license_with_openssl(self):
        import base64
        import json
        import subprocess
        from cryptography.hazmat.primitives import serialization
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
        from license_server.device_agent import verify_authorization
        from license_server.core import canonical_json
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            server_private = Ed25519PrivateKey.generate()
            server_public = server_private.public_key()
            public_path = root / 'server-public.pem'
            public_path.write_bytes(server_public.public_bytes(
                serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo))
            raw = server_public.public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
            payload = {"schema":"DLS-AUTHORIZATION-V1", "license_id":"unit-test-license",
                       "serial":STATE['DEVICE_SERIAL'], "fingerprint":STATE['FINGERPRINT'],
                       "issued_at":"2026-11-06T10:00:00Z", "key_id":__import__('hashlib').sha256(raw).hexdigest()[:16],
                       "authorization_status":"ACTIVE", "signature_algorithm":"Ed25519",
                       "signature_encoding":"base64", "device_verification":"DEVICE_AGENT_ED25519_V1"}
            auth = root / 'authorization.json'
            auth.write_text(json.dumps({"payload":payload,"signature":base64.b64encode(
                server_private.sign(canonical_json(payload))).decode('ascii')}), encoding='utf-8')
            state = root / 'identity.state'
            state.write_text('DEVICE_SERIAL={}\nFINGERPRINT={}\n'.format(
                STATE['DEVICE_SERIAL'], STATE['FINGERPRINT']), encoding='utf-8')
            result = verify_authorization(auth, state, public_path)
            self.assertEqual(result['result'], 'AUTHORIZATION_VALID')
            self.assertEqual(result['signature_verification'], 'ED25519_VALID')
            tampered = dict(payload); tampered['hostname'] = 'TAMPERED'
            auth.write_text(json.dumps({"payload":tampered,"signature":base64.b64encode(
                server_private.sign(canonical_json(payload))).decode('ascii')}), encoding='utf-8')
            with self.assertRaises(Exception):
                verify_authorization(auth, state, public_path)

    def test_device_agent_signs_challenge_with_device_private_key(self):
        import base64
        from cryptography.hazmat.primitives import serialization
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
        from license_server.device_agent import sign_challenge
        from license_server.core import canonical_json
        with tempfile.TemporaryDirectory() as tmp:
            private = Ed25519PrivateKey.generate()
            path = Path(tmp) / 'device-private.pem'
            path.write_bytes(private.private_bytes(serialization.Encoding.PEM,
                serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
            path.chmod(0o600)
            challenge = {'schema':'DLS-DEVICE-CHALLENGE-V1','challenge_id':'id-1',
                'serial':STATE['DEVICE_SERIAL'],'fingerprint':STATE['FINGERPRINT'],
                'nonce':'a' * 64,'purpose':'ENROLLMENT','issued_at':'2026-11-06T10:00:00Z',
                'expires_at':'2026-11-06T10:02:00Z'}
            state_path = Path(tmp) / 'identity.state'
            state_path.write_text('DEVICE_SERIAL={}\nFINGERPRINT={}\n'.format(STATE['DEVICE_SERIAL'], STATE['FINGERPRINT']), encoding='utf-8')
            response = sign_challenge(challenge, str(path), str(state_path))
            private.public_key().verify(base64.b64decode(response['signature']), canonical_json(challenge))
            self.assertEqual(response['challenge_id'], 'id-1')

    def test_device_public_key_replacement_is_not_implicit(self):
        from cryptography.hazmat.primitives import serialization
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
        with tempfile.TemporaryDirectory() as tmp:
            store = LicenseStore(Path(tmp))
            store.register_ssh_device(dict(STATE), '192.0.2.10', 'root', 22, None, 'test')
            first = Ed25519PrivateKey.generate().public_key().public_bytes(
                serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo).decode('ascii')
            second = Ed25519PrivateKey.generate().public_key().public_bytes(
                serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo).decode('ascii')
            store.register_device_public_key(STATE['DEVICE_SERIAL'], STATE['FINGERPRINT'], first, 'test')
            with self.assertRaisesRegex(ValueError, '拒绝自动替换'):
                store.register_device_public_key(STATE['DEVICE_SERIAL'], STATE['FINGERPRINT'], second, 'test')

    def test_device_challenge_nonce_is_one_time_and_signed_by_device_key(self):
        import base64
        from cryptography.hazmat.primitives import serialization
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
        from license_server.core import canonical_json
        with tempfile.TemporaryDirectory() as tmp:
            store = LicenseStore(Path(tmp))
            store.register_ssh_device(dict(STATE), '192.0.2.10', 'root', 22, None, 'test')
            private = Ed25519PrivateKey.generate()
            public = private.public_key().public_bytes(
                serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo).decode('ascii')
            store.register_device_public_key(STATE['DEVICE_SERIAL'], STATE['FINGERPRINT'], public, 'test')
            challenge = store.create_device_challenge(STATE['DEVICE_SERIAL'], STATE['FINGERPRINT'])
            response = {'challenge_id':challenge['challenge_id'], 'serial':challenge['serial'],
                        'fingerprint':challenge['fingerprint'], 'nonce':challenge['nonce'],
                        'signature':base64.b64encode(private.sign(canonical_json(challenge))).decode('ascii')}
            result = store.verify_device_challenge(challenge, response)
            self.assertEqual(result['result'], 'DEVICE_CHALLENGE_VERIFIED')
            with self.assertRaisesRegex(ValueError, '已使用'):
                store.verify_device_challenge(challenge, response)

    def _device_agent_install_script(self, root, agent_data, server_public_data):
        import ast
        import base64
        import inspect
        from license_server.ssh import enroll_device_agent_over_ssh
        tree = ast.parse(inspect.getsource(enroll_device_agent_over_ssh))
        node = next(n for n in ast.walk(tree) if isinstance(n, ast.Assign)
                    and any(isinstance(t, ast.Name) and t.id == 'script' for t in n.targets))
        script = next(n.value for n in ast.walk(node.value)
                      if isinstance(n, ast.Constant) and isinstance(n.value, str)
                      and n.value.startswith('import os,base64'))
        script = script.replace('__AGENT__', base64.b64encode(agent_data).decode('ascii'))
        script = script.replace('__SERVER_PUB__', base64.b64encode(server_public_data).decode('ascii'))
        script = script.replace("'/var/lib/rk3588-device-id'", repr(str(root / 'var/lib/rk3588-device-id')))
        script = script.replace("'/usr/local/sbin/dls-device-agent'", repr(str(root / 'usr/local/sbin/dls-device-agent')))
        script = script.replace("'/usr/local/sbin'", repr(str(root / 'usr/local/sbin')))
        script = script.replace("'/etc/device-license'", repr(str(root / 'etc/device-license')))
        compile(script, 'dls-device-agent-install.py', 'exec')
        return script

    def test_device_agent_install_script_compiles(self):
        from pathlib import Path
        from cryptography.hazmat.primitives import serialization
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
        from license_server.device_agent import __file__ as agent_file
        private = Ed25519PrivateKey.generate()
        public = private.public_key().public_bytes(
            serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            script = self._device_agent_install_script(root, Path(agent_file).read_bytes(), public)
            self.assertIn("'genpkey','-algorithm','ED25519'", script)
            self.assertIn('device-ed25519-private.pem', script)
            self.assertIn('server-ed25519-public.pem', script)

    def test_device_agent_install_creates_and_reuses_keypair_without_rotation(self):
        import contextlib
        import json
        import io
        from pathlib import Path
        from cryptography.hazmat.primitives import serialization
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
        from license_server.device_agent import __file__ as agent_file
        private = Ed25519PrivateKey.generate()
        public = private.public_key().public_bytes(
            serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            script = self._device_agent_install_script(root, Path(agent_file).read_bytes(), public)
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                exec(compile(script, 'dls-device-agent-install.py', 'exec'), {'__name__':'__main__'})
            result = json.loads(output.getvalue().strip().splitlines()[-1])
            self.assertEqual(result['result'], 'DEVICE_AGENT_ENROLLED')
            private_path = Path(result['private_key_path'])
            public_path = Path(result['public_key_path'])
            agent_path = Path(result['agent_path'])
            self.assertEqual(private_path.stat().st_mode & 0o777, 0o600)
            self.assertTrue(agent_path.is_file())
            before = private_path.read_bytes()
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                exec(compile(script, 'dls-device-agent-install.py', 'exec'), {'__name__':'__main__'})
            self.assertEqual(private_path.read_bytes(), before)
            self.assertEqual(json.loads(output.getvalue().strip().splitlines()[-1])['device_key_id'], result['device_key_id'])


if __name__ == "__main__":
    unittest.main()
