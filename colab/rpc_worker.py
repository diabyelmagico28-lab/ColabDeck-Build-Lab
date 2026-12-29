# ColabDeck • خلية خاصة، لا تشاركها ولا تحفظها مع رمز الجلسة.
import getpass
import ipaddress
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import time
import urllib.error
import urllib.request


def prepare_rpc(role, authkey="", revision=""):
    """Use an installed binary, otherwise build both hosts from the same llama.cpp revision."""
    if authkey:
        if not shutil.which("tailscale"):
            raise RuntimeError("ثبّت Tailscale وشغّل tailscaled أولًا، أو استخدم عنوان WireGuard خاصًا.")
        status_check = subprocess.run(["tailscale", "status"], capture_output=True, text=True, check=False, timeout=15)
        if status_check.returncode != 0 and "Logged out" not in (status_check.stdout + status_check.stderr) and "NeedsLogin" not in (status_check.stdout + status_check.stderr):
            raise RuntimeError("خدمة tailscaled غير جاهزة. تأكد من تشغيلها أولًا.")
        import tempfile
        fd, auth_path = tempfile.mkstemp(prefix="cd_ts_")
        try:
            os.chmod(auth_path, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                f.write(authkey.strip())
                f.flush()
            subprocess.run(["tailscale", "up", "--auth-key=file:" + auth_path], check=True, timeout=60)
        finally:
            try:
                Path(auth_path).unlink(missing_ok=True)
            except OSError as exc:
                print(f"⚠️ Could not remove temporary authkey file: {exc}")
    pinned_rev = (revision or os.environ.get("COLABDECK_LLAMA_CPP_REF", "")).strip()
    names = ["llama-server"] if role == "coordinator" else ["ggml-rpc-server", "rpc-server"]
    for name in names:
        if shutil.which(name):
            return shutil.which(name)
    src = Path.cwd() / "colabdeck-llama.cpp"
    if not (src / ".git").exists():
        subprocess.run(["git", "clone", "--depth=1", "https://github.com/ggml-org/llama.cpp.git", str(src)], check=True, timeout=300)
    def git(*args):
        return subprocess.check_output(["git", "-C", str(src), *args], text=True, timeout=120).strip()
    if pinned_rev and git("rev-parse", "HEAD") != pinned_rev:
        git("fetch", "--depth=1", "origin", pinned_rev)
        git("checkout", "--detach", pinned_rev)
    elif not pinned_rev:
        print("⚠️ COLABDECK_LLAMA_CPP_REF not set; using cloned HEAD:", git("rev-parse", "HEAD"))
    build = src / "build"
    subprocess.run(["cmake", "-S", str(src), "-B", str(build), "-DGGML_RPC=ON",
                    "-DGGML_CUDA=ON", "-DLLAMA_BUILD_TESTS=OFF", "-DLLAMA_BUILD_TOOLS=ON",
                    "-DCMAKE_CUDA_ARCHITECTURES=native", "-DCMAKE_BUILD_TYPE=Release"], check=True, timeout=300)
    subprocess.run(["cmake", "--build", str(build), "--target", names[0], "-j", "2"], check=True, timeout=1800)
    os.environ["COLABDECK_RPC_REVISION"] = git("rev-parse", "HEAD")
    os.environ["PATH"] = str(build / "bin") + os.pathsep + os.environ.get("PATH", os.defpath)
    return str(build / "bin" / names[0])


def run_worker(url, token, key, private_ip, name, revision):
    binary = prepare_rpc("worker", key, revision)
    host = private_ip or subprocess.check_output(["tailscale", "ip", "-4"], text=True).splitlines()[0].strip()
    addr = ipaddress.IPv4Address(host)
    if not any(addr in ipaddress.ip_network(cidr) for cidr in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10")):
        raise ValueError("استخدم عنوان شبكة خاصة فقط.")
    port = 50052

    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *args, **kwargs):
            return None

    opener = urllib.request.build_opener(NoRedirect)
    def send(suffix):
        rows = subprocess.check_output(["nvidia-smi", "--query-gpu=name,memory.total,memory.free",
            "--format=csv,noheader,nounits"], text=True, timeout=5).strip().splitlines()
        gpus = [r.rsplit(",", 2) for r in rows]
        body = dict(name=name, rpc_addr=f"{host}:{port}", gpu_name=" + ".join(g[0] for g in gpus),
                    vram_total_gb=sum(float(g[1]) for g in gpus)/1024,
                    vram_free_gb=sum(float(g[2]) for g in gpus)/1024)
        req = urllib.request.Request(url.rstrip("/") + "/api/cluster/workers" + suffix,
            data=json.dumps(body).encode(), headers={"Content-Type": "application/json", "Authorization": "Bearer " + token})
        with opener.open(req, timeout=8) as response:
            return json.load(response)

    proc = subprocess.Popen([binary, "-H", host, "-p", str(port)])
    try:
        for _ in range(60):
            if proc.poll() is not None:
                raise RuntimeError("توقف خادم RPC. راجع سجل الخلية.")
            try:
                with socket.create_connection((host, port), timeout=1):
                    break
            except OSError:
                time.sleep(1)
        else:
            raise RuntimeError("خادم RPC غير جاهز.")
        wid = send("")["worker_id"]
        print("تم تسجيل الخادم. اترك هذه الخلية تعمل.")
        while proc.poll() is None:
            time.sleep(6)
            if proc.poll() is not None:
                break
            try:
                send("/" + wid + "/heartbeat")
            except urllib.error.HTTPError as exc:
                if exc.code in (401, 403, 404):
                    print("انتهت الجلسة أو تمت إزالة الخادم.")
                    return
                print("إعادة محاولة الاتصال بالمنسّق", exc.code)
            except OSError:
                print("تعذّر الاتصال بالمنسّق. ستتم إعادة المحاولة.")
    finally:
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
