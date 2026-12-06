"""db-bootstrap: create or update the Wiki.js DB role from inside the VPC (Issue #6).

Runs with the app security group in the private-app subnets, so a successful run also
proves that the app SG reaches RDS on 5432. Idempotent: safe to run on every apply.
Returns a summary with no secret values (Terraform stores it in state).
"""

import json
import os
import ssl

import boto3
import pg8000.native
from pg8000.native import identifier, literal

CA_BUNDLE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "rds-global-bundle.pem")

secrets = boto3.client("secretsmanager")


def _read_secret(arn):
    return json.loads(secrets.get_secret_value(SecretId=arn)["SecretString"])


def app_credentials(arn, username, client=None):
    """Return ({username, password}, generated) for the app login.

    The secret starts with no value: the first run generates a password and stores it, so
    the password never passes through Terraform. Later runs reuse the stored value.
    """
    client = client or secrets
    try:
        value = json.loads(client.get_secret_value(SecretId=arn)["SecretString"])
        if value.get("username") == username and value.get("password"):
            return value, False
    except client.exceptions.ResourceNotFoundException:
        pass  # no version yet

    # Alphanumeric only: safe in connection URLs and SQL literals.
    password = client.get_random_password(PasswordLength=32, ExcludePunctuation=True)["RandomPassword"]
    value = {"username": username, "password": password}
    client.put_secret_value(SecretId=arn, SecretString=json.dumps(value))
    return value, True


def role_statements(app_user, password, dbname, exists):
    """SQL run as the master user. Kept separate so it can be unit-tested."""
    verb = "ALTER" if exists else "CREATE"
    return [
        f"{verb} ROLE {identifier(app_user)} WITH LOGIN PASSWORD {literal(password)}",
        # Membership lets the master user (and DMS in #9, which connects as master) work on
        # the tables Wiki.js creates. RDS masters aren't superusers, so they need this.
        f"GRANT {identifier(app_user)} TO CURRENT_USER",
        # Owning the database gives the app the public schema too (owned by
        # pg_database_owner since PostgreSQL 15), where Wiki.js creates its tables.
        f"ALTER DATABASE {identifier(dbname)} OWNER TO {identifier(app_user)}",
    ]


def _connect(user, password, host, port, dbname):
    tls = ssl.create_default_context(cafile=CA_BUNDLE)  # verify RDS's certificate
    return pg8000.native.Connection(
        user, host=host, port=port, database=dbname, password=password, ssl_context=tls, timeout=15
    )


def handler(event, context):
    host = os.environ["DB_HOST"]
    port = int(os.environ.get("DB_PORT", "5432"))
    dbname = os.environ["DB_NAME"]
    app_user = os.environ["APP_USERNAME"]

    master = _read_secret(os.environ["MASTER_SECRET_ARN"])
    app, generated = app_credentials(os.environ["APP_SECRET_ARN"], app_user)

    con = _connect(master["username"], master["password"], host, port, dbname)
    try:
        exists = bool(con.run("SELECT 1 FROM pg_roles WHERE rolname = :r", r=app_user))
        for sql in role_statements(app_user, app["password"], dbname, exists):
            con.run(sql)
        server_version = con.run("SHOW server_version")[0][0]
    finally:
        con.close()

    # Prove the app login itself works, over TLS, through the app security group.
    con = _connect(app_user, app["password"], host, port, dbname)
    try:
        who, owner, tls = con.run(
            "SELECT current_user, pg_get_userbyid(d.datdba), s.ssl "
            "FROM pg_database d, pg_stat_ssl s "
            "WHERE d.datname = current_database() AND s.pid = pg_backend_pid()"
        )[0]
    finally:
        con.close()

    result = {
        "role": who,
        "role_created": not exists,
        "password_generated": generated,
        "database_owner": owner,
        "app_login_tls": tls,
        "server_version": server_version,
    }
    print(json.dumps(result))
    return result
