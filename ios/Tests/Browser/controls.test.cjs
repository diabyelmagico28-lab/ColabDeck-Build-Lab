// Run from repository root with node ios/Tests/Browser/controls.test.cjs.
// Isolated DOM fixtures exercise the exact bundled script without a network.
const assert = require('node:assert/strict')
const { test } = require('node:test')
const source = require('node:fs').readFileSync('ios/ColabDeck/Services/BrowserControls.txt','utf8')
const run = new Function('document','location','getComputedStyle','innerWidth','innerHeight','host','operation','nonce','step',source)
const location = new URL('https://site.example/settings')
let manual=false
const style=()=>({visibility:'visible',opacity:'1'})
const elements=[]
function element(tag, name, type, value=''){
 const index=elements.length
 const el={tagName:tag, name, type, value, isConnected:true,clicked:0,
  getAttribute(){return null}, getBoundingClientRect(){return {top:index*30,left:0,width:90,height:24}},
  getClientRects(){return [1]},closest(){return null},matches(selector){return selector.includes('password')&&this.type==='password'},
  contains(o){return this===o}, click(){this.clicked++},dispatchEvent(){},maxLength:-1}
 elements.push(el)
 return el
}
const box=element('TEXTAREA','وصف','textarea','confidential text')
const choice=element('SELECT','Theme','select-one')
choice.options=['Day','Night'].map(text=>({text,matches(){return false}}))
const toggle=element('INPUT','تنبيهات','checkbox')
const button=element('BUTTON','Save','button')
element('INPUT','API Key','text')
element('INPUT','pass','password')
element('INPUT','hidden','hidden')
const document={body:{innerText:''},title:'Preferences',
 querySelectorAll(q){return q.includes('captcha')?(manual?[elements[5]]:[]):elements},
 elementFromPoint(x,y){return elements[Math.floor(y/30)]}}
const call=(op='inspect',step={},nonce='1',host=location.hostname)=>run(document,location,style,420,900,host,op,nonce,step)
const apply=(id,action,value,nonce)=>call('apply',{id,action,value},nonce)
test('browser controls enforce safe operation and manual confirmation', () => {
 let rows=call()
 assert.deepEqual(JSON.parse(rows).map(x=>x.kind),['fill','select','toggle','click'])
 assert(!rows.includes('confidential text'))
 assert.equal(apply(0,'click'),false)
 call();assert.equal(apply(0,'fill','changed','stale'),false)
 call();assert.equal(apply(0,'fill','changed'),true);assert.equal(box.value,'changed')
 assert.equal(apply(0,'fill','again'),false)
 call();assert.equal(apply(1,'select','Night'),true);assert.equal(choice.selectedIndex,1)
 call();assert.equal(apply(2,'toggle'),true);assert.equal(toggle.clicked,1)
 call();button.name='Delete';assert.equal(apply(3,'click'),false);assert.equal(button.clicked,0)
 button.name='Save';call();assert.equal(apply(3,'click'),true);assert.equal(button.clicked,1)
 call();box.value='someone edited';assert.equal(apply(0,'fill','overwrite'),false)
 call();location.pathname='/changed';assert.equal(apply(3,'click'),false)
 call();manual=true;assert.equal(apply(3,'click'),'manual');manual=false
 assert.equal(apply(3,'click'),false)
 assert.equal(call('inspect',{},'1','other.example'),null)
 document.title='Access denied';assert.equal(call(),'manual')
 assert.equal(button.clicked,1)
})
