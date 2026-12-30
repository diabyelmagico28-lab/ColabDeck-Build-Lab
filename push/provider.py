"""Optional standalone APNs provider. Keep the signing key off notebook hosts."""
import hmac
import os
import threading
import time
from pathlib import Path
from typing import Literal

import httpx
import jwt
from fastapi import FastAPI, Header, HTTPException
from pydantic import BaseModel, ConfigDict, Field

app = FastAPI(openapi_url=None, docs_url=None, redoc_url=None)
_lock = threading.Lock()
_cached = None
_titles = {"awaiting_approval":"مهمة تنتظر موافقتك", "completed":"اكتملت المهمة", "failed":"تعذر إكمال المهمة"}


class Event(BaseModel):
    model_config = ConfigDict(extra="forbid")
    device: str = Field(pattern=r"^[a-f0-9]{32,512}$")
    run: str = Field(pattern=r"^agent_[a-f0-9]{10}$")
    workspace: str = Field(pattern=r"^[a-f0-9]{32}$")
    event: str = Field(pattern=r"^[a-f0-9]{32}$")
    state: Literal["awaiting_approval","completed","failed"]


def provider_token():
    global _cached
    with _lock:
        now = int(time.time())
        if not _cached or not 0 <= now - _cached[0] < 2400:
            signed = jwt.encode({"iss":os.environ["APNS_TEAM_ID"],"iat":now},
                                Path(os.environ["APNS_KEY_PATH"]).read_bytes(),
                                algorithm="ES256",headers={"kid":os.environ["APNS_KEY_ID"]})
            _cached = now,signed
        return _cached[1]


@app.post("/push")
def push(event: Event, authorization: str = Header(default="")):
    secret = os.environ.get("COLABDECK_PUSH_SECRET","")
    if len(secret)<32 or not hmac.compare_digest(authorization.encode(),("Bearer "+secret).encode()):
        raise HTTPException(401,"Unauthorized")
    host = "api.sandbox.push.apple.com" if os.environ.get("APNS_ENV")=="development" else "api.push.apple.com"
    payload = {"aps":{"alert":{"title":"ColabDeck","body":_titles[event.state]},"sound":"default"},
               "workspace":event.workspace,"run":event.run}
    try:
        headers = {"authorization":"bearer "+provider_token(), "apns-topic":os.environ["APNS_TOPIC"],
                   "apns-push-type":"alert","apns-priority":"10","apns-collapse-id":event.run,
                   "apns-expiration":str(int(time.time())+1800)}
        with httpx.Client(http2=True,trust_env=False,timeout=5,follow_redirects=False) as client:
            response=client.post(f"https://{host}/3/device/{event.device}",headers=headers,json=payload)
        if response.status_code!=200:
            raise HTTPException(502,"APNs rejected notification")
    except HTTPException:
        raise
    except Exception:
        raise HTTPException(503,"Push provider unavailable") from None
    return {"sent":True}
