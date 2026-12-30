"""Supervise one ingress at a time. Never own or restart the agent process."""
import hashlib
import hmac
import http.client
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import time
from urllib.parse import urlsplit


def routes(primary, raw=""):
    if primary == "none":
        return []
    items = json.loads(raw or "[]")
    if not isinstance(items, list) or len(items)>6:
        raise ValueError("Expected up to six HTTPS tunnel profiles")
    seen = set()
    for item in items:
        if not isinstance(item, dict) or item.get("provider") not in ("zrok","frp","rathole"):
            raise ValueError("Invalid tunnel provider")
        if set(item)-{"url","provider","visibility","name","config"} or not all(isinstance(v,str) for v in item.values()):
            raise ValueError("Unknown tunnel option")
        origin = item.get("url","").removesuffix("/").lower()
        if (len(origin)>270 or not re.fullmatch(r"https://[a-z0-9.-]+(?::[0-9]{1,5})?",origin)
                or origin in seen or urlsplit(origin).port == 0):
            raise ValueError("Each tunnel requires a unique HTTPS origin without credentials or path")
        seen.add(origin)
        item["url"] = origin
        if item.setdefault("visibility","private") not in ("private","public"):
            raise ValueError("Invalid visibility")
        if "name" in item and (item["provider"]!="zrok" or item["visibility"]!="public"
                or not re.fullmatch(r"public:[a-z0-9-]{1,63}",item["name"])):
            raise ValueError("Only explicit public zrok2 names can be started automatically")
        if "config" in item and (item["provider"]=="zrok" or not Path(item["config"]).is_absolute()):
            raise ValueError("Use an absolute path to a trusted client configuration")
    if primary=="cloudflared":
        return [dict(provider=primary,visibility="public")] + [r for r in items if r["visibility"]=="public"]
    first = next((r for r in items if r["provider"]==primary),None)
    if first is None:
        raise ValueError("Configure COLABDECK_TUNNELS for the selected provider")
    return [first]+[r for r in items if r is not first and r["visibility"]==first["visibility"]]


def command(item,port):
    if "name" in item:
        return ["zrok2","share","public",f"http://127.0.0.1:{port}","-n",item["name"],"--headless"]
    if "config" not in item:
        return []  # Existing managed ingress, including private zrok access.
    if not Path(item["config"]).is_file():
        raise ValueError("Missing tunnel client configuration")
    prefix = ["frpc","-c"] if item["provider"]=="frp" else ["rathole","--client"]
    return prefix+[item["config"]]


def matches(key,nonce,data):
    expected=hmac.new(key.encode(),("colabdeck-route-v1:"+nonce).encode(),hashlib.sha256).hexdigest()
    return isinstance(data,dict) and isinstance(data.get("proof"),str) and data["proof"].isascii() and hmac.compare_digest(expected,data["proof"])


def probe(origin,key,local=False):
    # Never forward a bearer token to a candidate or follow a redirect.
    conn=None
    try:
        dest=urlsplit(origin)
        if dest.scheme!="https" and not (local and dest.scheme=="http" and dest.hostname in ("127.0.0.1","localhost","::1")):
            return False
        cls=http.client.HTTPSConnection if dest.scheme=="https" else http.client.HTTPConnection
        conn=cls(dest.hostname,dest.port,timeout=4)
        nonce=secrets.token_hex(16)
        conn.request("GET","/api/tunnel/probe?nonce="+nonce,headers={"Cache-Control":"no-store"})
        response=conn.getresponse()
        return response.status==200 and matches(key,nonce,json.loads(response.read(512)))
    except (OSError,ValueError,http.client.HTTPException):
        return False
    finally:
        if conn:
            conn.close()


class TunnelManager:
    def __init__(self,profiles,port,key,folder,cloudflare=None):
        self.profiles=profiles
        self.port=port
        self.key=key
        self.folder=Path(folder)
        self.cloudflare=cloudflare or (lambda:shutil.which("cloudflared"))
        self.index=0
        self.active=self.process=self.log=self.started=None
        self.failures=self.rounds=self.next_try=0
        self.logfile=self.folder/"cloudflared.log"

    def close(self):
        proc=self.process
        if proc is not None and proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=3)
        if self.log:
            self.log.close()
        self.log=self.process=self.active=self.started=None

    def _rotate(self,now):
        self.close()
        self.failures=0
        self.index=(self.index+1)%len(self.profiles)
        if not self.index:
            self.rounds=min(5,self.rounds+1)
        self.next_try=now+(min(60,2**self.rounds) if not self.index else 2)

    def _launch(self,item):
        if item["provider"]=="cloudflared":
            binary=self.cloudflare()
            if not binary:
                raise OSError("cloudflared missing")
            argv=[binary,"tunnel","--url",f"http://127.0.0.1:{self.port}","--no-autoupdate"]
            self.log=self.logfile.open("w",encoding="utf8")
        else:
            argv=command(item,self.port)
        if argv:
            env={k:v for k,v in os.environ.items() if k not in
                 ("COLABDECK_TOKEN","COLABDECK_PUSH_SECRET","GITHUB_TOKEN","GH_TOKEN","HF_TOKEN")}
            self.process=subprocess.Popen(argv,stdout=self.log or subprocess.DEVNULL,
                                          stderr=subprocess.STDOUT,stdin=subprocess.DEVNULL,env=env)

    def probe(self,url):
        return probe(url,self.key)

    def tick(self,now=None):
        now=time.monotonic() if now is None else now
        if not self.profiles or now<self.next_try:
            return None
        item=self.profiles[self.index]
        if self.started is None:
            self.started=now
            try:
                self._launch(item)
            except (OSError,ValueError,KeyError,StopIteration,RuntimeError,http.client.HTTPException) as exc:
                print(item["provider"],"unavailable:",type(exc).__name__,flush=True)
                self._rotate(now)
                return None
        if self.process is not None and self.process.poll() is not None:
            self._rotate(now)
            return None
        url=self.active or item.get("url")
        if not url and self.log:
            try:
                with self.logfile.open("rb") as stream:
                    match=re.search(rb"https://[a-zA-Z0-9-]+\.trycloudflare\.com\b",stream.read(131072))
                    if match:
                        url=match[0].decode()
            except OSError:
                self._rotate(now)
                return None
        if url and self.probe(url):
            self.failures=self.rounds=0
            if not self.active:
                self.active=url
                return url
        else:
            self.failures+=1
            if (self.active and self.failures>=2) or (not self.active and now-self.started>=(60 if self.log else 15)):
                print(item["provider"],"not reachable, retrying ingress only",flush=True)
                self._rotate(now)
        return None
