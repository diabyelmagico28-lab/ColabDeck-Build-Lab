import json
import sys
import unittest
from pathlib import Path
from unittest.mock import patch, MagicMock

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import tunnel_manager as t
import colab_agent as a

profiles = [{"provider":"frp","url":"https://one.example","visibility":"private"},
            {"provider":"zrok","url":"https://two.example","visibility":"public","name":"public:demo"},
            {"provider":"rathole","url":"https://three.example","visibility":"private"}]


class Tunnels(unittest.TestCase):
    def test_privacy(self):
        routes=t.routes("frp",json.dumps(profiles))
        self.assertEqual([r["provider"] for r in routes],["frp","rathole"])
        self.assertEqual(t.routes("cloudflared","")[0]["provider"],"cloudflared")
        self.assertEqual([r["provider"] for r in t.routes("cloudflared",json.dumps(profiles))],["cloudflared","zrok"])
        self.assertEqual(t.routes("none",""),[])
        with self.assertRaises(ValueError):t.routes("frp","")

    def test_invalid(self):
        for url in ["http://host","https://user@host","https://host?q=1","https://host/path","https://host#fragment","https://host:abc","https://example.com\\@attacker"]:
            with self.subTest(url=url),self.assertRaises(ValueError):
                t.routes("frp",json.dumps([dict(profiles[0],url=url)]))
        with self.assertRaises(ValueError):t.routes("zrok",json.dumps([dict(profiles[1],visibility="private")]))
        with self.assertRaises(ValueError):t.routes("frp",json.dumps([profiles[0],profiles[0]]))

    def test_argv(self):
        self.assertEqual(t.command(profiles[1],8765),["zrok2","share","public","http://127.0.0.1:8765","-n","public:demo","--headless"])
        self.assertEqual(t.command(profiles[0],8765),[])
        with patch.object(Path,"is_file",return_value=True):
            for p,cmd in [(0,["frpc","-c"]),(2,["rathole","--client"])]:
                path=str(Path.cwd()/"config.toml")
                self.assertEqual(t.command(dict(profiles[p],config=path),8765),cmd+[path])

    def test_probe_identity(self):
        key="test-key-for-probe-only"
        with patch.object(a,"AUTH_TOKEN",key):
            nonce="a"*32
            proof=a.tunnel_probe(nonce)
            self.assertTrue(t.matches(key,nonce,proof))
            self.assertFalse(t.matches(key,"b"*32,proof))
            self.assertFalse(t.matches("other",nonce,proof))
            self.assertNotIn(key,str(proof))
            with self.assertRaises(a.HTTPException):a.tunnel_probe("bad")

    def test_recover_live_agent(self):
        m=t.TunnelManager(t.routes("frp",json.dumps(profiles)),8765,"local",Path.cwd())
        ok={"https://one.example"}
        with patch.object(m,"probe",side_effect=lambda url:url in ok):
            self.assertEqual(m.tick(0),"https://one.example")
            ok.clear()
            self.assertIsNone(m.tick(10))
            self.assertEqual(m.active,"https://one.example")
            self.assertIsNone(m.tick(20))
            ok.add("https://three.example")
            self.assertEqual(m.tick(30),"https://three.example")
            self.assertIsNone(m.tick(40))
            self.assertEqual(m.active,"https://three.example")

    def test_exit_and_backoff(self):
        m=t.TunnelManager(t.routes("frp",json.dumps(profiles)),8765,"local",Path.cwd())
        with patch.object(m,"probe",return_value=False) as probe:
            m.tick(0)
            m.tick(60)
            self.assertIsNone(m.active)
            count=probe.call_count
            m.tick(61)
            self.assertEqual(probe.call_count,count)

    def test_cloudflare_failure_does_not_prevent_switch(self):
        m=t.TunnelManager(t.routes("cloudflared",json.dumps([dict(profiles[0],visibility="public")])),8765,"local",Path.cwd(),
                          lambda: (_ for _ in ()).throw(OSError("offline")))
        with patch.object(m,"probe",return_value=True):
            m.tick(0)
            self.assertEqual(m.tick(10),"https://one.example")
            self.assertIsNone(m.process)


    def test_process_exit_and_cleanup(self):
        with __import__("tempfile").TemporaryDirectory() as folder:
            import os
            proc=MagicMock()
            proc.poll.return_value=None
            m=t.TunnelManager(t.routes("cloudflared",""),8765,"local",folder,lambda:"cloudflared")
            with patch.dict(os.environ,{"COLABDECK_TOKEN":"private-test-only"}), \
                 patch.object(t.subprocess,"Popen",return_value=proc) as start, \
                 patch.object(m,"probe",return_value=True):
                m.tick(0)
                self.assertNotIn("COLABDECK_TOKEN",start.call_args.kwargs["env"])
                self.assertNotIn("shell",start.call_args.kwargs)
                m.log.write("https://example.trycloudflare.com")
                m.log.flush()
                self.assertEqual(m.tick(1),"https://example.trycloudflare.com")
                proc.poll.return_value=1
                m.tick(2)
                self.assertIsNone(m.process)
                proc.poll.return_value=None
                m.tick(6)
                m.close()
                proc.terminate.assert_called_once()
                self.assertEqual(start.call_count,2)

    def test_probe_never_follows_redirect_or_sends_credentials(self):
        with patch.object(t.http.client,"HTTPSConnection") as connect:
            conn=connect.return_value
            conn.getresponse.return_value.status=302
            self.assertFalse(t.probe("https://one.example","private-test-only"))
            conn.request.assert_called_once()
            self.assertNotIn("private-test-only",str(conn.request.call_args))
            conn.close.assert_called_once()
            self.assertFalse(t.probe("http://one.example","private-test-only"))
            connect.assert_called_once()

    def test_shared_iphone_contract(self):
        import re
        src=(Path(__file__).resolve().parents[2]/"ios/Tests/ColabDeckTests/ContractTests.swift").read_text("utf8")
        expected=re.search(r'test-key-for-probe-only"\),\s*"([a-f0-9]{64})"',src)
        self.assertIsNotNone(expected)
        self.assertTrue(t.matches("test-key-for-probe-only","a"*32,{"proof":expected[1]}))

    def test_both_generated_launchers(self):
        import ast, base64, hashlib, zlib
        root=Path(t.__file__).parent
        for nb in ["ColabDeck_Launcher.ipynb","Kaggle_Launcher.ipynb"]:
            code="".join(json.loads((root/nb).read_bytes())["cells"][1]["source"])
            tree=ast.parse(code)
            block=next(node.value.value for node in tree.body if isinstance(node,ast.Assign)
                       and getattr(node.targets[0],"id",None)=="TUNNEL_B64")
            self.assertEqual(hashlib.sha256(zlib.decompress(base64.b64decode(block))).digest(),
                             hashlib.sha256(Path(t.__file__).read_bytes()).digest())
            self.assertIn("tunnel_manager.tick()",code)
            body=code.split("# 8. A failed tunnel")[1].split("except KeyboardInterrupt:")[0]
            self.assertNotIn("agent_proc.terminate",body)
