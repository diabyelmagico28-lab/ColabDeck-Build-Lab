#!/usr/bin/env python3
"""Generate standalone ColabDeck_Launcher.ipynb (Google Colab) and Kaggle_Launcher.ipynb (Kaggle T4 x2)."""

from __future__ import annotations

import base64
import json
import zlib
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent
CORE_PATH = BASE_DIR / "agent_core.py"
AGENT_PATH = BASE_DIR / "colab_agent.py"
CATALOG_PATH = BASE_DIR / "model_catalog.json"
COLAB_OUT_PATH = BASE_DIR / "ColabDeck_Launcher.ipynb"
KAGGLE_OUT_PATH = BASE_DIR / "Kaggle_Launcher.ipynb"


def encode_payload(path: Path) -> str:
    raw = path.read_bytes()
    compressed = zlib.compress(raw, level=9)
    b64 = base64.b64encode(compressed).decode("ascii")
    return "\n".join(b64[i : i + 100] for i in range(0, len(b64), 100))


def to_source_lines(text: str) -> list[str]:
    lines = text.splitlines(keepends=True)
    if lines and lines[-1].endswith("\n"):
        lines[-1] = lines[-1][:-1]
    return lines


def make_code_cell(agent_b64: str, catalog_b64: str, target: str) -> str:
    is_kaggle = target == "kaggle"
    title = (
        "#@title 🚀 تشغيل ColabDeck v3.2 على Kaggle (GPU T4 × 2 عند التوفر)"
        if is_kaggle
        else "#@title 🚀 تشغيل ColabDeck v3.2 (اضغط هنا لبدء الجلسة)"
    )
    work_dir_expr = (
        'Path("/kaggle/working/colabdeck") if Path("/kaggle/working").exists() else Path.cwd() / "colabdeck_runtime"'
        if is_kaggle
        else 'Path("/content/colabdeck") if Path("/content").exists() else Path.cwd() / "colabdeck_runtime"'
    )
    backend_expr = '"kaggle-t4x2"' if is_kaggle else '"google-colab" if Path("/content").exists() else "kaggle-or-local"'
    ollama_env_block = '''ollama_env = os.environ.copy()
    try:
        cards = subprocess.check_output(["nvidia-smi", "--query-gpu=uuid", "--format=csv,noheader"],
                                        text=True, timeout=5).strip().splitlines()
    except (OSError, subprocess.SubprocessError):
        cards = []
    visible = ollama_env.get("CUDA_VISIBLE_DEVICES")
    if len(cards) >= 2 and (visible is None or len(set(x.strip() for x in visible.split(",") if x.strip())) >= 2):
        ollama_env["OLLAMA_SCHED_SPREAD"] = "1"
        ollama_env["OLLAMA_NUM_PARALLEL"] = "1"
        print("Requested multi-GPU scheduling on this host. Verify VRAM per device after loading.")'''

    return f'''{title}
enable_rpc = False #@param {{type:"boolean"}}
persist_on_mounted_drive = False #@param {{type:"boolean"}}
install_video_25d_deps = True #@param {{type:"boolean"}}
tunnel_provider = "cloudflared" #@param ["cloudflared"]
port = 8765 #@param {{type:"integer"}}

import base64
import html
import importlib.metadata
import importlib.util
import io
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import time
import urllib.parse
import urllib.request
import zlib
from pathlib import Path
from IPython.display import HTML, display

CORE_B64 = """
{encode_payload(CORE_PATH)}
"""
BACKEND_TEMPLATES_B64 = """
{encode_payload(BASE_DIR / 'backend_templates.py')}
"""
WHATIF_CHAPTERS_B64 = """
{encode_payload(BASE_DIR / 'whatif_chapters.py')}
"""
AGENT_B64 = """
{agent_b64}
"""
CATALOG_B64 = """
{catalog_b64}
"""

WORK_DIR = {work_dir_expr}
WORK_DIR.mkdir(parents=True, exist_ok=True)
DATA_DIR = WORK_DIR
if persist_on_mounted_drive:
    drive = Path("/content/drive/MyDrive")
    if not drive.is_dir():
        raise RuntimeError("اربط Google Drive أولًا أو ألغِ حفظ البيانات عليه.")
    DATA_DIR = drive / "ColabDeck"
else:
    print("مساحة العمل مؤقتة. احفظ ملفاتك قبل إنهاء الجلسة.")
MEDIA_DIR = DATA_DIR / "media"
MEDIA_DIR.mkdir(parents=True, exist_ok=True)
WORKSPACE_DIR = DATA_DIR / "workspace"
WORKSPACE_DIR.mkdir(parents=True, exist_ok=True)

# 0. Clean up any stale ColabDeck agent or tunnel if re-running the cell
for key in ("tunnel_proc", "agent_proc"):
    previous = globals().get(key)
    if isinstance(previous, subprocess.Popen) and previous.poll() is None:
        previous.terminate()
        try:
            previous.wait(timeout=6)
        except subprocess.TimeoutExpired:
            previous.kill()
            previous.wait()

# 1. Extract embedded control agent & catalog
WORKER_B64 = """
{encode_payload(BASE_DIR / 'rpc_worker.py')}
"""
worker_file = WORK_DIR / "rpc_worker.py"
worker_file.write_bytes(zlib.decompress(base64.b64decode(WORKER_B64)))
if enable_rpc:
    import runpy
    rpc_tools = runpy.run_path(str(worker_file))
    rpc_tools["prepare_rpc"]("coordinator", rpc_tools["getpass"].getpass("TAILSCALE_AUTHKEY (اتركه فارغًا لشبكة متصلة): "))
(WORK_DIR / "agent_core.py").write_bytes(zlib.decompress(base64.b64decode(CORE_B64)))
(WORK_DIR / "backend_templates.py").write_bytes(zlib.decompress(base64.b64decode(BACKEND_TEMPLATES_B64)))
(WORK_DIR / "whatif_chapters.py").write_bytes(zlib.decompress(base64.b64decode(WHATIF_CHAPTERS_B64)))
(WORK_DIR / "colab_agent.py").write_bytes(zlib.decompress(base64.b64decode(AGENT_B64)))
(WORK_DIR / "model_catalog.json").write_bytes(zlib.decompress(base64.b64decode(CATALOG_B64)))
print("✅ Extracted colab_agent.py (v3.2) & model_catalog.json to", WORK_DIR)

# 2. Check GPU(s)
if shutil.which("nvidia-smi"):
    gpu_out = subprocess.run(
        ["nvidia-smi", "--query-gpu=name,memory.total", "--format=csv,noheader"],
        capture_output=True, text=True, check=False, timeout=10
    ).stdout.strip()
    print("🖥️ GPU(s):\\n" + (gpu_out or "Unknown"))
else:
    print("⚠️ لم يتم اكتشاف GPU! يفضّل تفعيل GPU من إعدادات الجلسة.")

# 3. Install ONLY missing Python packages (protects preinstalled PyTorch/NumPy on Kaggle & Colab!)
def _has_module(mod_name: str) -> bool:
    try:
        return importlib.util.find_spec(mod_name) is not None
    except (ModuleNotFoundError, ValueError):
        return False

pkg_map = [
    ("tree_sitter", "tree-sitter==0.27.0"),
    ("tree_sitter_swift", "tree-sitter-swift==0.7.6"),
    ("tree_sitter_kotlin", "tree-sitter-kotlin==1.2.0"),
    ("tree_sitter_dart", "tree-sitter-dart==0.1.0"),
    ("huggingface_hub", "huggingface_hub"),
    ("yaml", "pyyaml"),
    ("fastapi", "fastapi"),
    ("uvicorn", "uvicorn[standard]"),
    ("pydantic", "pydantic"),
    ("PIL", "pillow"),
    ("numpy", "numpy"),
    ("requests", "requests"),
    ("httpx", "httpx"),
    ("qrcode", "qrcode[pil]"),
]
if install_video_25d_deps:
    pkg_map.extend([
        ("transformers", "transformers"),
        ("accelerate", "accelerate"),
        ("imageio", "imageio[ffmpeg]"),
        ("safetensors", "safetensors"),
        ("ftfy", "ftfy"),
        ("sentencepiece", "sentencepiece"),
        ("google.protobuf", "protobuf"),
    ])

missing = [pip_name for mod_name, pip_name in pkg_map if not _has_module(mod_name)]
if install_video_25d_deps:
    need_diffusers = True
    try:
        dv = importlib.metadata.version("diffusers")
        parts = [int(p) for p in re.findall(r"\\d+", dv)[:2]]
        if len(parts) >= 2 and (parts[0], parts[1]) >= (0, 36):
            need_diffusers = False
    except Exception:
        need_diffusers = True
    if need_diffusers:
        missing.append("diffusers>=0.36.0")

if missing:
    print("📦 Installing missing Python packages:", ", ".join(missing))
    subprocess.run([sys.executable, "-m", "pip", "install", "-q"] + missing, check=True, timeout=600)
else:
    print("✅ All required Python packages are already installed.")

# 4. Ensure pciutils/zstd/ffmpeg & start Ollama (reuse if already running!)
apt_missing = []
if not shutil.which("lspci"):
    apt_missing.append("pciutils")
if not shutil.which("zstd"):
    apt_missing.append("zstd")
if not shutil.which("ffmpeg") or not shutil.which("ffprobe"):
    apt_missing.append("ffmpeg")
if apt_missing:
    subprocess.run(["apt-get", "-qq", "update"], check=False, timeout=180)
    if subprocess.run(["apt-get", "install", "-y", *apt_missing], timeout=300).returncode:
        print("تعذّر تثبيت بعض الأدوات. راجع سجل التثبيت أعلاه.")

if not shutil.which("ollama"):
    print("🦙 Installing Ollama...")
    import hashlib
    ollama_url = os.getenv("COLABDECK_OLLAMA_INSTALL_URL", "https://ollama.com/install.sh")
    with urllib.request.urlopen(ollama_url, timeout=45) as stream:
        installer = stream.read()
    expected = os.getenv("COLABDECK_OLLAMA_INSTALL_SHA256", "").strip().lower()
    digest = hashlib.sha256(installer).hexdigest()
    if expected and digest != expected:
        raise RuntimeError("Ollama installer SHA256 mismatch")
    if not expected:
        print("⚠️ COLABDECK_OLLAMA_INSTALL_SHA256 not set (set it to pin installer hash); downloaded SHA256:", digest)
    else:
        print("✅ Verified Ollama installer SHA256:", digest)
    subprocess.run(["sh"], input=installer, check=True, timeout=300)

def _ollama_alive():
    try:
        urllib.request.urlopen("http://127.0.0.1:11434/api/tags", timeout=1)
        return True
    except Exception:
        return False

ollama_log = None
if _ollama_alive():
    print("✅ Reusing Ollama. Existing GPU scheduling settings remain unchanged.")
else:
    {ollama_env_block}
    ollama_log = open(WORK_DIR / "ollama.log", "w", encoding="utf-8", errors="replace")
    subprocess.Popen(["ollama", "serve"], env=ollama_env, stdout=ollama_log, stderr=subprocess.STDOUT)
    for _ in range(30):
        if _ollama_alive():
            print("✅ Ollama is ready.")
            break
        time.sleep(1)
    else:
        print("⚠️ Ollama took longer than expected; continuing anyway.")

# 5. Start ColabDeck FastAPI Control Agent
TOKEN = secrets.token_urlsafe(24)
env = os.environ.copy()
env["COLABDECK_TOKEN"] = TOKEN
env["COLABDECK_OLLAMA_URL"] = "http://127.0.0.1:11434"
env["COLABDECK_MEDIA_DIR"] = str(MEDIA_DIR)
env["COLABDECK_WORKSPACE_DIR"] = str(WORKSPACE_DIR)
env["COLABDECK_BACKEND"] = {backend_expr}

agent_log = open(WORK_DIR / "agent.log", "w", encoding="utf-8", errors="replace")
agent_proc = subprocess.Popen(
    [sys.executable, "-m", "uvicorn", "colab_agent:app", "--host", "127.0.0.1", "--port", str(port)],
    cwd=str(WORK_DIR),
    env=env,
    stdout=agent_log,
    stderr=subprocess.STDOUT,
)

for _ in range(30):
    if agent_proc.poll() is not None:
        agent_log.close()
        raise RuntimeError("ColabDeck Agent exited early:\\n" + (WORK_DIR / "agent.log").read_text(encoding="utf-8", errors="ignore"))
    try:
        req = urllib.request.Request(
            f"http://127.0.0.1:{{port}}/api/health",
            headers={{"Authorization": f"Bearer {{TOKEN}}"}},
        )
        with urllib.request.urlopen(req, timeout=2) as r:
            if r.status == 200:
                print("✅ ColabDeck Agent v3.2 is running on port", port)
                break
    except Exception:
        time.sleep(0.5)
else:
    agent_proc.terminate()
    try:
        agent_proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        agent_proc.kill()
        agent_proc.wait(timeout=3)
    agent_log.close()
    raise RuntimeError("ColabDeck Agent failed to respond. Check " + str(WORK_DIR / "agent.log"))

# 6. Start Cloudflare Quick Tunnel
cf_bin = WORK_DIR / "cloudflared"
if shutil.which("cloudflared"):
    cf_cmd = shutil.which("cloudflared")
else:
    import hashlib
    cf_tag = os.getenv("COLABDECK_CLOUDFLARED_TAG", "latest").strip() or "latest"
    cf_api = (
        f"https://api.github.com/repos/cloudflare/cloudflared/releases/tags/{{cf_tag}}"
        if cf_tag != "latest"
        else "https://api.github.com/repos/cloudflare/cloudflared/releases/latest"
    )
    cf_req = urllib.request.Request(cf_api, headers={{"User-Agent": "ColabDeck-Launcher/3.2"}})
    with urllib.request.urlopen(cf_req, timeout=30) as stream:
        release = json.load(stream)
    asset = next(a for a in release["assets"] if a["name"] == "cloudflared-linux-amd64")
    expected_cf = (os.getenv("COLABDECK_CLOUDFLARED_SHA256", "").strip().lower())
    def verified(path):
        if not path.is_file():
            return False
        actual = hashlib.sha256(path.read_bytes()).hexdigest()
        if expected_cf:
            return actual == expected_cf
        return "sha256:" + actual == (asset.get("digest") or "")
    if not verified(cf_bin):
        part = cf_bin.with_suffix(".part")
        urllib.request.urlretrieve(asset["browser_download_url"], str(part))
        if not verified(part):
            part.unlink(missing_ok=True)
            raise RuntimeError("cloudflared SHA256 mismatch or missing digest")
        part.chmod(0o755)
        part.replace(cf_bin)
    cf_cmd = str(cf_bin)

tunnel_log_path = WORK_DIR / "cloudflared.log"
tunnel_log = open(tunnel_log_path, "w", encoding="utf-8", errors="replace")
tunnel_proc = subprocess.Popen(
    [cf_cmd, "tunnel", "--url", f"http://127.0.0.1:{{port}}", "--no-autoupdate"],
    stdout=tunnel_log,
    stderr=subprocess.STDOUT,
)

TUNNEL_URL = None
url_re = re.compile(r"https://[a-zA-Z0-9-]+\\.trycloudflare\\.com")
for _ in range(60):
    if tunnel_proc.poll() is not None:
        break
    time.sleep(1)
    if tunnel_log_path.exists():
        content = tunnel_log_path.read_text(encoding="utf-8", errors="ignore")
        m = url_re.search(content)
        if m:
            TUNNEL_URL = m.group(0)
            break

if not TUNNEL_URL:
    agent_proc.terminate()
    tunnel_proc.terminate()
    tunnel_log.close()
    agent_log.close()
    raise RuntimeError("Could not obtain Cloudflare tunnel URL. Check " + str(tunnel_log_path))

# Wait until cloudflared registers a connection and the public URL resolves/responds
tunnel_ready = False
tunnel_registered = False
print("⏳ Waiting for Cloudflare tunnel DNS & connection...", flush=True)
for _ in range(45):
    if tunnel_proc.poll() is not None:
        agent_proc.terminate()
        tunnel_log.close()
        agent_log.close()
        raise RuntimeError("Cloudflare tunnel exited early with code " + str(tunnel_proc.returncode))
    if not tunnel_registered and tunnel_log_path.exists():
        log_txt = tunnel_log_path.read_text(encoding="utf-8", errors="ignore")
        if "Registered tunnel connection" in log_txt:
            tunnel_registered = True
    try:
        req = urllib.request.Request(TUNNEL_URL + "/", headers={{"User-Agent": "ColabDeck-Probe/1.0"}})
        with urllib.request.urlopen(req, timeout=4) as probe_res:
            if 200 <= probe_res.status < 500:
                tunnel_ready = True
                break
    except Exception:
        pass
    time.sleep(1)

if not tunnel_ready:
    print("⚠️ النفق لم يستجب للفحص الذاتي بعد؛ قد يحتاج 15–30 ثانية لانتشار DNS على شبكتك.", flush=True)

# 7. Build deep link & QR code pairing card
params = urllib.parse.urlencode({{"url": TUNNEL_URL, "token": TOKEN}})
DEEP_LINK = f"colabdeck://connect?{{params}}"

import qrcode
qr = qrcode.QRCode(border=2, box_size=6)
qr.add_data(DEEP_LINK)
qr.make(fit=True)
qr_img = qr.make_image(fill_color="#0f172a", back_color="#ffffff")
buf = io.BytesIO()
qr_img.save(buf, format="PNG")
qr_b64 = base64.b64encode(buf.getvalue()).decode("ascii")

card_html = f"""
<div dir="rtl" data-colabdeck-pairing="{{html.escape(DEEP_LINK)}}" style="
    font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif;
    background: linear-gradient(135deg, #0f172a 0%, #1e293b 100%);
    color: #f8fafc; padding: 24px; border-radius: 18px; max-width: 560px;
    box-shadow: 0 12px 32px rgba(0,0,0,0.35); border: 1px solid #334155;">
  <h2 style="margin: 0 0 8px 0; color: #38bdf8;">🚀 ColabDeck v3.2 جاهز للاتصال!</h2>
  <p style="margin: 0 0 16px 0; color: #cbd5e1; font-size: 14px;">
    اضغط الزر بالأسفل لربط الجلسة تلقائياً بتطبيق الآيفون، أو امسح رمز QR من داخل التطبيق.
  </p>
  <a href="{{html.escape(DEEP_LINK)}}" style="
      display: inline-block; background: #0ea5e9; color: #ffffff;
      text-decoration: none; font-weight: 700; padding: 12px 24px;
      border-radius: 12px; margin-bottom: 18px;">
    📲 ربط تلقائي بتطبيق ColabDeck
  </a>
  <div style="background: #ffffff; display: inline-block; padding: 10px; border-radius: 12px; margin: 0 16px 18px 0; vertical-align: middle;">
    <img src="data:image/png;base64,{{qr_b64}}" alt="ColabDeck QR" width="160" height="160" style="display:block;" />
  </div>
  <div dir="ltr" style="background: #0b1120; padding: 12px; border-radius: 10px; font-family: monospace; font-size: 12px; word-break: break-all;">
    <div style="color: #94a3b8;">Tunnel URL:</div>
    <div style="color: #38bdf8; margin-bottom: 8px;">{{html.escape(TUNNEL_URL)}}</div>
    <details><summary>إظهار الرمز الخاص — لا تشارك المخرجات</summary>
    <div style="color: #a7f3d0;">{{html.escape(TOKEN)}}</div></details>
  </div>
</div>
"""
display(HTML(card_html))
print("ℹ️ اترك هذه الخلية تعمل طوال مدة الجلسة. لإيقاف الخادم اضغط زر Stop.")

# 8. Live status heartbeat monitoring BOTH agent and tunnel
started = time.time()
try:
    while True:
        time.sleep(30)
        elapsed_min = int((time.time() - started) // 60)
        if agent_proc.poll() is not None:
            print("⚠️ Agent exited with code", agent_proc.returncode, flush=True)
            break
        if tunnel_proc.poll() is not None:
            print("⚠️ Cloudflare tunnel exited with code", tunnel_proc.returncode, "— re-run cell to reconnect.", flush=True)
            break
        tunnel_ok = False
        try:
            probe_req = urllib.request.Request(TUNNEL_URL + "/", headers={{"User-Agent": "ColabDeck-Probe/1.0"}})
            with urllib.request.urlopen(probe_req, timeout=5) as probe_res:
                tunnel_ok = 200 <= probe_res.status < 500
        except Exception:
            tunnel_ok = False
        if tunnel_ok:
            print(f"🟢 ColabDeck v3.2 active • {{elapsed_min}} min elapsed • {{TUNNEL_URL}}", flush=True)
        else:
            print(f"⚠️ Agent running but tunnel unreachable • {{elapsed_min}} min elapsed • {{TUNNEL_URL}}", flush=True)
except KeyboardInterrupt:
    print("🛑 Stopping ColabDeck services...")
finally:
    for p in (agent_proc, tunnel_proc):
        if p.poll() is None:
            p.terminate()
            try:
                p.wait(timeout=5)
            except subprocess.TimeoutExpired:
                p.kill()
                p.wait(timeout=3)
    for f in (agent_log, tunnel_log, ollama_log):
        if f is not None:
            try:
                f.close()
            except Exception:
                pass
'''


def build_notebook(target: str) -> dict:
    agent_b64 = encode_payload(AGENT_PATH)
    catalog_b64 = encode_payload(CATALOG_PATH)

    if target == "kaggle":
        name = "Kaggle_Launcher.ipynb"
        markdown_intro = """# ⚡ ColabDeck v3.2 — مشغّل Kaggle `GPU T4 × 2` (30GB VRAM)

هذا النوتبوك الموحّد مخصّص لـ **Kaggle** للاستفادة من **كارتين T4 معاً (30GB VRAM)** وجلسات أطول تصل إلى **9–12 ساعة** (30 ساعة أسبوعياً مجاناً).

### خطوات التشغيل:
1. من إعدادات النوتبوك يميناً: فعّل **Accelerator: GPU T4 x2** وفعّل **Internet: On**.
2. اضغط تشغيل الخلية التالية (`▶`).
3. امسح رمز **QR Code** من تطبيق **ColabDeck** على الآيفون (عند بدء Ollama جديد بكرتين متاحين نطلب توزيع الحمل. الملاءمة تعتمد على حجم النموذج والسياق ولا تُضمن.).
"""
    else:
        name = "ColabDeck_Launcher.ipynb"
        markdown_intro = """# 🚀 ColabDeck v3.2 — مشغّل الذكاء الاصطناعي والوكلاء واستوديو 2.5D

هذا النوتبوك الموحّد يربط جلسة **Google Colab (GPU)** بتطبيق **ColabDeck** على الآيفون (`.ipa`).

### خطوات التشغيل (ضغطة واحدة فقط):
1. تأكد من تفعيل GPU من القائمة: `Runtime → Change runtime type → T4 GPU` (أو L4 / A100).
2. اضغط زر التشغيل `▶` في الخلية التالية.
3. بعد ~20 ثانية سيظهر لك **زر ربط مباشر** و **QR Code** — اضغط الزر داخل التطبيق أو امسح الكود لبدء التثبيت والمحادثة والوكلاء المتعددين وتوليد فيديوهات **2.5D**!
"""

    code_cell = make_code_cell(agent_b64, catalog_b64, target)

    return {
        "nbformat": 4,
        "nbformat_minor": 5,
        "metadata": {
            "colab": {
                "name": name,
                "provenance": [],
                "gpuClass": "standard",
                "collapsed_sections": [],
            },
            "kernelspec": {
                "name": "python3",
                "display_name": "Python 3",
            },
            "language_info": {
                "name": "python",
            },
            "accelerator": "GPU",
        },
        "cells": [
            {
                "cell_type": "markdown",
                "id": f"colabdeck-{target}-intro",
                "metadata": {},
                "source": to_source_lines(markdown_intro),
            },
            {
                "cell_type": "code",
                "id": f"colabdeck-{target}-launcher",
                "metadata": {"cellView": "form"},
                "execution_count": None,
                "outputs": [],
                "source": to_source_lines(code_cell),
            },
        ],
    }


def main() -> None:
    colab_nb = build_notebook("colab")
    COLAB_OUT_PATH.write_text(json.dumps(colab_nb, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"Generated {COLAB_OUT_PATH} ({COLAB_OUT_PATH.stat().st_size} bytes)")

    kaggle_nb = build_notebook("kaggle")
    KAGGLE_OUT_PATH.write_text(json.dumps(kaggle_nb, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"Generated {KAGGLE_OUT_PATH} ({KAGGLE_OUT_PATH.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
