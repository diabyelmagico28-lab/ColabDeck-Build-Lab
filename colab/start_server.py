#!/usr/bin/env python3
"""Standalone launcher for ColabDeck Control Agent on Home PC, RunPod, Modal, or Vast.ai."""

from __future__ import annotations

import argparse
import os
import json
import tunnel_manager as tunnels
import secrets
import shutil
import socket
import subprocess
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser(description="Start ColabDeck Control Agent v3.2")
    p.add_argument("--host", default="127.0.0.1", help="Bind host (use 0.0.0.0 for LAN/direct access)")
    p.add_argument("--port", type=int, default=8765, help="Agent HTTP port")
    p.add_argument("--backend", default="local", choices=["local", "cloud-gpu"], help="Backend label")
    p.add_argument("--tunnel", default="cloudflared", choices=["cloudflared","zrok","frp","rathole","none"], help="Optional tunnel provider")
    p.add_argument("--ollama-url", default="http://127.0.0.1:11434", help="Ollama server URL")
    p.add_argument("--media-dir", default=str(Path.home() / ".colabdeck" / "media"), help="Directory for generated 2.5D media")
    p.add_argument("--token", default="", help="Optional fixed bearer token (auto-generated if omitted)")
    return p.parse_args()


def detect_lan_ip() -> str:
    try:
        candidates = []
        for line in subprocess.check_output(["ip", "-4", "-o", "addr", "show", "scope", "global"], text=True, timeout=2).splitlines():
            if " inet " in line:
                ip_str = line.split(" inet ", 1)[1].split("/")[0].strip()
                if ip_str and not ip_str.startswith("127."):
                    candidates.append(ip_str)
        for prefix in ("192.168.", "10."):
            for ip_str in candidates:
                if ip_str.startswith(prefix):
                    return ip_str
        for ip_str in candidates:
            parts = ip_str.split(".")
            if len(parts) == 4 and parts[0] == "172" and parts[1].isdigit() and 16 <= int(parts[1]) <= 31:
                return ip_str
        if candidates:
            return candidates[0]
    except (OSError, subprocess.SubprocessError) as exc:
        print(f"ℹ️ detect_lan_ip ip-cmd skipped: {exc}", file=sys.stderr)
    try:
        ip = socket.gethostbyname(socket.gethostname())
        if ip and not ip.startswith("127."):
            return ip
    except OSError as exc:
        print(f"ℹ️ detect_lan_ip gethostbyname skipped: {exc}", file=sys.stderr)
    return "127.0.0.1"


def resolve_display_host(bind_host: str) -> str:
    """Only advertise LAN IP when binding to 0.0.0.0."""
    if bind_host == "0.0.0.0":
        return detect_lan_ip()
    return bind_host


def resolve_local_connect_host(bind_host: str) -> str:
    """Use loopback when bound to wildcard addresses, otherwise connect to the explicit bind host."""
    if bind_host in ("0.0.0.0", "::", ""):
        return "127.0.0.1"
    return bind_host


def print_pairing(public_url: str, token: str, temporary=False) -> None:
    params = urllib.parse.urlencode({"url": public_url, ("code" if temporary else "token"): token})
    deep_link = f"colabdeck://connect?{params}"
    print("\n" + "=" * 60)
    print("🚀 ColabDeck Agent v3.2 Ready!")
    print(f"URL:       {public_url}")
    if not temporary: print(f"Token:     {token}")
    print(f"Deep Link: {deep_link}")
    print("=" * 60 + "\n", flush=True)
    try:
        import qrcode  # type: ignore

        out_png = Path.cwd() / "colabdeck_pairing_qr.png"
        qr = qrcode.QRCode(border=2, box_size=8)
        qr.add_data(deep_link)
        qr.make(fit=True)
        qr.make_image(fill_color="#0f172a", back_color="#ffffff").save(out_png)
        print(f"QR code saved to: {out_png}", flush=True)
    except Exception as exc:
        print(f"ℹ️ QR code generation skipped: {exc}", file=sys.stderr, flush=True)


def main() -> None:
    args = parse_args()
    token = args.token.strip() or os.environ.get("COLABDECK_TOKEN") or secrets.token_urlsafe(24)
    script_dir = Path(__file__).resolve().parent
    media_dir = Path(args.media_dir)
    media_dir.mkdir(parents=True, exist_ok=True)
    workspace_dir = media_dir.parent / "colabdeck_workspace"
    workspace_dir.mkdir(parents=True, exist_ok=True)

    env = os.environ.copy()
    profiles = tunnels.routes(args.tunnel, os.environ.get("COLABDECK_TUNNELS",""))
    if args.tunnel == "cloudflared" and len(profiles)==1 and not shutil.which("cloudflared"):
        print("cloudflared unavailable. Using direct connection only.")
        profiles = []
    env["COLABDECK_VERIFIED_ORIGINS"] = " ".join(r["url"] for r in profiles if "url" in r)
    env["COLABDECK_TOKEN"] = token
    env["COLABDECK_OLLAMA_URL"] = args.ollama_url
    env["COLABDECK_MEDIA_DIR"] = str(media_dir)
    env["COLABDECK_WORKSPACE_DIR"] = str(workspace_dir)
    env["COLABDECK_BACKEND"] = args.backend

    agent_proc = subprocess.Popen(
        [
            sys.executable,
            "-m",
            "uvicorn",
            "colab_agent:app",
            "--host",
            args.host,
            "--port",
            str(args.port),
        ],
        cwd=str(script_dir),
        env=env,
    )

    manager = tunnels.TunnelManager(profiles,args.port,token,media_dir)
    try:
        local_host = resolve_local_connect_host(args.host)
        for _ in range(30):
            if agent_proc.poll() is not None:
                print(f"❌ ColabDeck Agent exited early with code {agent_proc.returncode}.", file=sys.stderr)
                sys.exit(agent_proc.returncode or 1)
            try:
                req = urllib.request.Request(
                    f"http://{local_host}:{args.port}/api/health",
                    headers={"Authorization": f"Bearer {token}"},
                )
                with urllib.request.urlopen(req, timeout=2) as resp:
                    if resp.status == 200:
                        break
            except Exception:
                time.sleep(0.5)
        else:
            print("❌ ColabDeck Agent did not become healthy on /api/health within 15s.", file=sys.stderr)
            sys.exit(1)

        display_host = resolve_display_host(args.host)
        public_url = f"http://{display_host}:{args.port}"
        if not profiles:
            print_pairing(public_url,token)
        while agent_proc.poll() is None:
            if profiles and tunnels.probe(f"http://{local_host}:{args.port}",token,local=True):
                url=manager.tick()
                if url:
                    try:
                        issue=urllib.request.Request(f"http://{local_host}:{args.port}/api/pair/issue",
                            method="POST",headers={"Authorization":f"Bearer {token}"})
                        with urllib.request.urlopen(issue,timeout=5) as response:
                            print_pairing(url,json.load(response)["code"],temporary=True)
                    except (ValueError,KeyError,OSError):
                        manager.active=None
                        print("Pairing unavailable, retrying.")
            time.sleep(10 if manager.active else 2)
    except KeyboardInterrupt:
        print("\n🛑 Stopping ColabDeck Agent...")
    finally:
        manager.close()
        if agent_proc.poll() is None:
            agent_proc.terminate()
            try:
                agent_proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                agent_proc.kill()
                agent_proc.wait(timeout=3)


if __name__ == "__main__":
    main()
