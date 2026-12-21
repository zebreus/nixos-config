# Stalwart with nixpkgs' test settings, the bridge for alice, a fake Google
# that keeps the mail it gets, and the bridge's metrics in Prometheus, through
# an OpenTelemetry collector like the monitoring's.
stalwart-module:
let
  domain = "acme.test";
  credentials = builtins.toJSON {
    client_id = "client";
    client_secret = "secret";
    refresh_token = "refresh";
    token_uri = "http://127.0.0.1:8090/token";
  };
in
{
  name = "gmail-send";

  nodes.machine = { pkgs, ... }: {
    disabledModules = [ "services/mail/stalwart.nix" ];
    imports = [
      ./module.nix
      "${stalwart-module}/nixos/modules/services/mail/stalwart/default.nix"
      "${stalwart-module}/nixos/modules/services/mail/stalwart/provision.nix"
      # alice and bob at acme.test.
      "${stalwart-module}/nixos/tests/stalwart/1.0/stalwart-config.nix"
    ];

    services.gmail-send = {
      enable = true;
      account = "alice@${domain}";
      address = "alice@gmail.example";
      credentials = "${pkgs.writeText "credentials" credentials}";
      api = "http://127.0.0.1:8090";
      metrics = "http://127.0.0.1:4318/v1/metrics";
    };

    services.opentelemetry-collector = {
      enable = true;
      settings = {
        receivers.otlp.protocols.http.endpoint = "127.0.0.1:4318";
        exporters."otlp_http/prometheus".endpoint = "http://127.0.0.1:9090/api/v1/otlp";
        service.pipelines.metrics = {
          receivers = [ "otlp" ];
          exporters = [ "otlp_http/prometheus" ];
        };
      };
    };
    services.prometheus = {
      enable = true;
      extraFlags = [ "--web.enable-otlp-receiver" ];
    };

    systemd.services.fake-google = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.ExecStart = pkgs.writers.writePython3 "fake-google" { } ''
        import json
        import os
        from http.server import BaseHTTPRequestHandler, HTTPServer


        class Google(BaseHTTPRequestHandler):
            def do_POST(self):
                body = self.rfile.read(int(self.headers["Content-Length"]))
                if self.path == "/token":
                    assert b"refresh_token=refresh" in body
                    self.answer(200, {"access_token": "a", "expires_in": 3600})
                elif os.path.exists("/tmp/gmail-down"):
                    self.answer(503, {"error": {"message": "Down"}})
                else:
                    assert self.headers["Authorization"] == "Bearer a"
                    with open("/tmp/sent", "wb") as file:
                        file.write(body)
                    self.answer(200, {"id": "gmail-id"})

            def answer(self, status, body):
                body = json.dumps(body).encode()
                self.send_response(status)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)


        HTTPServer(("127.0.0.1", 8090), Google).serve_forever()
      '';
    };

    environment.systemPackages = [
      # send <login> <password> <from> <to>... < mail: prints the last reply.
      (pkgs.writers.writePython3Bin "send" { } ''
        import smtplib
        import sys

        login, password, sender, *recipients = sys.argv[1:]
        with smtplib.SMTP_SSL("localhost", 465) as smtp:
            smtp.login(login, password)
            code, reply = smtp.mail(sender)
            for recipient in recipients:
                if code == 250:
                    code, reply = smtp.rcpt(recipient)
            if code == 250:
                code, reply = smtp.data(sys.stdin.buffer.read())
            print(code, reply.decode())
      '')
      # The subjects in bob's inbox.
      (pkgs.writers.writePython3Bin "subjects" { } ''
        from imaplib import IMAP4_SSL

        with IMAP4_SSL("localhost") as imap:
            imap.login("bob", "Ogisdhlbjknsgfbn1!")
            imap.select()
            _, [ids] = imap.search(None, "ALL")
            for id in ids.split():
                query = "BODY[HEADER.FIELDS (SUBJECT)]"
                _, [(_, subject), _] = imap.fetch(id, query)
                print(subject.decode().strip())
      '')
    ];
  };

  testScript = ''
    import base64
    import json
    import shlex

    alice = ["alice@${domain}", "Aslkjfvnskdjfbn1!"]


    def send(login, sender, recipients, mail):
        command = shlex.join(["send", *login, sender, *recipients])
        machine.succeed(f"echo {base64.b64encode(mail).decode()} | base64 -d > /tmp/mail")
        return machine.succeed(f"{command} < /tmp/mail").strip()


    machine.wait_for_unit("stalwart.service")
    machine.succeed("systemctl start stalwart-provision.service")
    machine.wait_for_open_port(465)
    machine.wait_for_open_port(8081)
    machine.wait_for_open_port(8090)

    mail = (
        b"From: Alice <alice@gmail.example>\r\n"
        b"To: Bob <bob@${domain}>,\r\n"
        b"  someone@example.org\r\n"
        b"Subject: =?utf-8?q?Gr=C3=BC=C3=9Fe?=\r\n"
        b"\r\n"
        + "Grüße\r\n.dotted\r\n".encode()
    )
    recipients = ["bob@${domain}", "someone@example.org", "hidden@example.org"]

    with subtest("Gmail sends the mail as it was written, with the hidden recipient in Bcc"):
        reply = send(alice, "alice@gmail.example", recipients, mail)
        assert reply == "250 2.0.0 Sent through Gmail as gmail-id", reply
        sent = base64.b64decode(machine.succeed("base64 -w0 /tmp/sent"))
        assert sent == b"Bcc: hidden@example.org\r\n" + mail, sent

    with subtest("Stalwart doesn't deliver it itself"):
        reply = send(alice, "alice@${domain}", ["bob@${domain}"], b"From: alice@${domain}\r\nSubject: Direct\r\n\r\nHi\r\n")
        assert reply.startswith("250 2.0.0 Message queued with id"), reply
        machine.wait_until_succeeds("subjects | grep -x 'Subject: Direct'")
        assert machine.succeed("subjects") == "Subject: Direct\n"

    with subtest("Bytes that aren't UTF-8 are refused"):
        reply = send(alice, "alice@gmail.example", ["bob@${domain}"], b"To: bob@${domain}\r\n\r\n\xfc\r\n")
        assert reply.startswith("554 5.3.0 "), reply

    with subtest("When Gmail is down, the client tries again later"):
        machine.succeed("touch /tmp/gmail-down")
        reply = send(alice, "alice@gmail.example", ["bob@${domain}"], b"To: bob@${domain}\r\n\r\nHi\r\n")
        assert reply == "451 4.3.0 Gmail answered 503 Service Unavailable: Down", reply

    with subtest("Only alice may send as the address"):
        reply = send(["bob@${domain}", "Ogisdhlbjknsgfbn1!"], "alice@gmail.example", ["bob@${domain}"], b"\r\n")
        assert reply.startswith("5"), reply

    with subtest("Prometheus has the mails by result and when the token worked"):
        def prometheus(query):
            command = ["curl", "-sf", "http://127.0.0.1:9090/api/v1/query", "--data-urlencode", f"query={query}"]
            return json.loads(machine.succeed(shlex.join(command)))["data"]["result"]

        def counted(_):
            result = prometheus('gmail_send_mails_total{job="gmail-send"}')
            mails = {series["metric"]["result"]: series["value"][1] for series in result}
            return mails == {"permanent": "1", "sent": "1", "temporary": "1"}

        # Its first try was before the fake Google started, the next one comes
        # after a minute.
        def refreshed(_):
            return prometheus("time() - gmail_send_token_refreshed_seconds < 300") != []

        machine.wait_for_open_port(9090)
        retry(counted, 60)
        retry(refreshed, 120)
  '';
}
