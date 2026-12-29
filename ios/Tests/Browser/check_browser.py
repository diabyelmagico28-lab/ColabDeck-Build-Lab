from playwright.sync_api import sync_playwright
from pathlib import Path
script=Path('ios/ColabDeck/Services/BrowserControls.txt').read_text()
with sync_playwright() as pw:
 b=pw.chromium.launch()
 p=b.new_page()
 p.route('**/*',lambda route:route.fulfill(content_type='text/html',body="""<!doctype html><body>
 <form hidden><input type=password><button>Sign in</button></form>
 <label>وصف القناة<textarea>original private content</textarea></label>
 <label>النمط<select><option>Light</option><option>Dark</option></select></label>
 <label>Notifications<input type=checkbox></label>
 <button onclick="this.textContent='Done'">Save</button>
 <input type=hidden value='private'><button style="visibility:hidden">Hidden</button>
 <a href="https://elsewhere.example/">External</a>
 <input hidden autocomplete="one-time-code" placeholder="OTP"><input placeholder="API Key">
 <a href="/page">Settings</a><input type="search" placeholder="بحث">
 </body>"""))
 p.goto('https://local.example/')
 import json
 def run(op,step=None,nonce='a',host='local.example'):
  return p.evaluate('async ({host,operation,step,nonce})=>{'+script+'}',dict(host=host,operation=op,step=step,nonce=nonce))
 def scan():return json.loads(run('inspect'))
 def apply(i,kind,value='',nonce='a'):return run('apply',dict(id=i,action=kind,value=value),nonce=nonce)
 rows=scan()
 print(rows)
 assert [r['kind'] for r in rows]==['fill','select','toggle','click','click','fill']
 assert not any(t in str(rows) for t in ['private','OTP','Hidden','External','API Key','Sign in'])
 assert not apply(0,'click')
 scan(); assert not apply(0,'fill','injected','bad')
 scan();assert apply(0,'fill','Hello');assert p.locator('textarea').input_value()=='Hello'
 assert not apply(0,'fill','again')
 scan();assert apply(1,'select','Dark')
 assert p.locator('select').input_value()=='Dark'
 scan();assert apply(2,'toggle');assert p.locator('input[type=checkbox]').is_checked()
 scan();p.get_by_text('Save').evaluate("e=>e.innerText='Change'");assert not apply(3,'click')
 scan();assert apply(3,'click');assert p.get_by_text('Done').count()==1
 scan();p.locator('textarea').fill('changed');assert not apply(0,'fill','not approved')
 assert run('inspect',host='unrelated.example')==None
 scan();p.evaluate("history.pushState({},'', '/new')");assert not apply(5,'fill','search')
 p.locator('form').evaluate('e=>e.hidden=false');assert run('inspect')=='manual'
 print('Browser interaction and stale-action checks passed')
 b.close()
