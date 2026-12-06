#!/usr/bin/env python3
"""Unit tests for the db-bootstrap Lambda (infra/target/data/lambda/handler.py).

No AWS or database: boto3 is stubbed and pg8000 comes from the built package
(`make db-bootstrap-build`, which `make test` runs first).
"""

import json
import os
import sys
import types
import unittest

LAMBDA = os.path.join(os.path.dirname(__file__), "..", "infra", "target", "data", "lambda")
sys.path[:0] = [os.path.join(LAMBDA, "build", "pkg"), LAMBDA]
sys.modules.setdefault("boto3", types.SimpleNamespace(client=lambda *_a, **_k: None))

import handler  # noqa: E402


class NotFound(Exception):
    pass


class FakeSecrets:
    """Just enough of the Secrets Manager client for app_credentials()."""

    exceptions = types.SimpleNamespace(ResourceNotFoundException=NotFound)

    def __init__(self, value=None):
        self.value = value
        self.puts = []

    def get_secret_value(self, SecretId):
        if self.value is None:
            raise NotFound(SecretId)
        return {"SecretString": self.value}

    def get_random_password(self, PasswordLength, ExcludePunctuation):
        assert ExcludePunctuation and PasswordLength >= 32
        return {"RandomPassword": "A1" * (PasswordLength // 2)}

    def put_secret_value(self, SecretId, SecretString):
        self.puts.append(SecretString)
        self.value = SecretString


class AppCredentials(unittest.TestCase):
    def test_first_run_generates_and_stores(self):
        sm = FakeSecrets()
        value, generated = handler.app_credentials("arn", "wikijs", sm)
        self.assertTrue(generated)
        self.assertEqual(value["username"], "wikijs")
        self.assertEqual(json.loads(sm.puts[0]), value)

    def test_later_runs_reuse_the_stored_password(self):
        sm = FakeSecrets(json.dumps({"username": "wikijs", "password": "kept"}))
        value, generated = handler.app_credentials("arn", "wikijs", sm)
        self.assertFalse(generated)
        self.assertEqual(value["password"], "kept")
        self.assertEqual(sm.puts, [])

    def test_wrong_username_is_regenerated(self):
        sm = FakeSecrets(json.dumps({"username": "someone-else", "password": "x"}))
        value, generated = handler.app_credentials("arn", "wikijs", sm)
        self.assertTrue(generated)
        self.assertEqual(value["username"], "wikijs")


class RoleStatements(unittest.TestCase):
    def test_create_when_missing_alter_when_present(self):
        self.assertTrue(handler.role_statements("wikijs", "pw", "wiki", False)[0].startswith('CREATE ROLE "wikijs"'))
        self.assertTrue(handler.role_statements("wikijs", "pw", "wiki", True)[0].startswith('ALTER ROLE "wikijs"'))

    def test_app_owns_the_database_and_master_is_a_member(self):
        sql = handler.role_statements("wikijs", "pw", "wiki", False)
        self.assertIn('GRANT "wikijs" TO CURRENT_USER', sql)
        self.assertIn('ALTER DATABASE "wiki" OWNER TO "wikijs"', sql)

    def test_values_are_quoted(self):
        create = handler.role_statements("wiki js", "it's", "wiki", False)[0]
        self.assertIn('"wiki js"', create)
        self.assertIn("'it''s'", create)


if __name__ == "__main__":
    unittest.main(verbosity=2)
