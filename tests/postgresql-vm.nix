{ pkgs, module }:

pkgs.testers.runNixOSTest {
  name = "postgresql";
  nodes.box = {
    imports = [ module ];
    postgresql = {
      enable = true;
      authMode = "scram";
      ensure = [
        {
          database = "newdb";
          role = "newrole";
          passwordFile = "/var/lib/pg-test/newrole-pw";
        }
      ];
      renames = [ { from = "olddb"; to = "newdb"; } ];
      roleRenames = [ { from = "oldrole"; to = "newrole"; } ];
    };
    systemd.tmpfiles.rules = [
      "d /var/lib/pg-test 0700 root root -"
      "f /var/lib/pg-test/newrole-pw 0600 root root - first-secret"
    ];
  };
  testScript = ''
    def sql(q, db="postgres"):
        return box.succeed(f"runuser -u postgres -- psql -v ON_ERROR_STOP=1 -d {db} -tAc \"{q}\"").strip()

    def login(pw):
        return f"PGPASSWORD={pw} psql -h 127.0.0.1 -U newrole -d newdb -tAc 'SELECT 1'"

    box.wait_for_unit("postgresql-ensure.service")

    with subtest("the role logs in over TCP with the password in its passwordFile"):
        box.succeed(login("first-secret"))

    with subtest("a new passwordFile content holds after ensure restarts, and the old one is refused"):
        box.succeed("printf second-secret > /var/lib/pg-test/newrole-pw")
        box.succeed("systemctl restart postgresql-ensure.service")
        box.succeed(login("second-secret"))
        box.fail(login("first-secret"))

    with subtest("an empty passwordFile fails ensure and leaves the password as it was"):
        box.succeed(": > /var/lib/pg-test/newrole-pw")
        box.fail("systemctl restart postgresql-ensure.service")
        box.succeed("systemctl is-failed postgresql-ensure.service")
        box.succeed("journalctl -u postgresql-ensure.service | grep -F 'postgresql.ensure: /var/lib/pg-test/newrole-pw is unreadable or empty'")
        box.succeed(login("second-secret"))
        box.succeed("printf second-secret > /var/lib/pg-test/newrole-pw")

    with subtest("the old names are renamed before postgresql-setup creates the new ones on boot"):
        sql("DROP DATABASE newdb")
        sql("DROP ROLE newrole")
        sql("CREATE ROLE oldrole LOGIN")
        sql("CREATE DATABASE olddb OWNER oldrole")
        sql("CREATE TABLE marker ()", db="olddb")
        box.shutdown()
        box.start()
        box.wait_for_unit("postgresql-ensure.service")
        box.succeed("systemctl is-active postgresql-rename.service")
        assert sql("SELECT count(*) FROM pg_tables WHERE tablename = 'marker'", db="newdb") == "1"
        assert sql("SELECT count(*) FROM pg_database WHERE datname = 'olddb'") == "0"
        assert sql("SELECT count(*) FROM pg_roles WHERE rolname = 'oldrole'") == "0"
        assert sql("SELECT count(*) FROM pg_roles WHERE rolname = 'newrole'") == "1"
  '';
}
