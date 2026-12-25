pkgs:
pkgs.writers.writePython3Bin "demo-wrapped"
  { libraries = [ pkgs.python3Packages.psycopg ]; }
  ''
    import os
    from http.server import BaseHTTPRequestHandler, HTTPServer

    import psycopg


    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            try:
                with psycopg.connect(
                    host=os.environ["PGHOST"],
                    dbname=os.environ["PGDATABASE"],
                    user=os.environ["PGUSER"],
                    password=os.environ["DEMO_PGPASS"],
                ) as conn:
                    row = conn.execute(
                        "SELECT current_database(), current_user"
                    ).fetchone()
                status, body = 200, "%s %s\n" % row
            except psycopg.Error as e:
                status, body = 500, "%s\n" % e
            data = body.encode()
            self.send_response(status)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)


    port = int(os.environ.get("PORT", "3000"))
    HTTPServer(("127.0.0.1", port), Handler).serve_forever()
  ''
