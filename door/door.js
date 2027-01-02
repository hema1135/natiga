(()=>{'use strict';

// ───── مواعيد الباب: منطق واحد للتطبيق وصفحة الطالب
const DNAME=['الأحد','الاثنين','الثلاثاء','الأربعاء','الخميس','الجمعة','السبت'];
const dDow=d=>{const[y,m,x]=d.split('-');return new Date(+y,m-1,+x).getDay()};
const dAdd=(d,n)=>{const[y,m,x]=d.split('-'),t=new Date(+y,m-1,+x+n);return t.getFullYear()+'-'+String(t.getMonth()+1).padStart(2,'0')+'-'+String(t.getDate()).padStart(2,'0')};
const dTime=m=>{const h=Math.floor(m/60),z=m%60;return (h%12||12)+(z?':'+String(z).padStart(2,'0'):'')+(h<12?' ص':' م')};
const dKey=(d,x)=>`${d}|${x.g}|${x.m}`;
// حصص يوم واحد: الأسبوعية والمضافة، ومعها هل أُلغيت
const dList=(D,d)=>[...(D.week||[]).filter(w=>w.w.includes(dDow(d))).map(w=>({g:w.g,m:w.m})),...(D.ex||[]).filter(e=>e.d===d).map(e=>({g:e.g,m:e.m,t:e.t,id:e.id}))].map(x=>({...x,off:(D.off||[]).includes(dKey(d,x))})).sort((a,b)=>a.m-b.m||a.g-b.g);
// تأخير معلن على حصة واحدة، بالدقائق
const dLate=(D,d,x)=>{const l=D.late;return l&&l.d===d&&l.m===x.m&&(!l.g||l.g===x.g)?l.n:0};

const API='https://flhfqrgjljltvbiwqhgj.supabase.co',KEY='sb_publishable_LPFm3NSzHYogB1Aldg5KFQ_UA_NdSwR',ID='DOOR-IBRAHIM-2026';
const GS=['أولى إعدادي','تانية إعدادي','تالتة إعدادي','أولى ثانوي','تانية ثانوي','تالتة ثانوي'];
const $=i=>document.getElementById(i),esc=t=>String(t??'').replace(/[&<>"']/g,c=>'&#'+c.charCodeAt(0)+';');
const store={get:k=>{try{return localStorage.getItem(k)}catch{return null}},set:(k,v)=>{try{localStorage.setItem(k,v)}catch{}}};
// توقيت القاهرة دائمًا، حتى لو ضُبط الهاتف على توقيت آخر
const cairo=t=>{const p=Object.fromEntries(new Intl.DateTimeFormat('en-CA',{timeZone:'Africa/Cairo',year:'numeric',month:'2-digit',day:'2-digit',hour:'2-digit',minute:'2-digit',hourCycle:'h23'}).formatToParts(t).map(x=>[x.type,x.value]));return{d:`${p.year}-${p.month}-${p.day}`,m:+p.hour*60+ +p.minute}};
const AR=['الأحد','الاثنين','التلات','الأربع','الخميس','الجمعة','السبت'],MON=['يناير','فبراير','مارس','أبريل','مايو','يونيو','يوليو','أغسطس','سبتمبر','أكتوبر','نوفمبر','ديسمبر'];
const dayName=(d,t)=>d===t?'النهاردة':d===dAdd(t,1)?'بكرة':AR[dDow(d)]+' '+(+d.slice(8))+' '+MON[d.slice(5,7)-1];
const span=n=>{const h=Math.floor(n/60),m=n%60,H=h===1?'ساعة':h===2?'ساعتين':h<11?h+' ساعات':h+' ساعة',M=m===1?'دقيقة':m===2?'دقيقتين':m<11?m+' دقايق':m+' دقيقة';return h&&m?H+' و'+M:h?H:M};
const tk=document.createElement('div');tk.id='tk';tk.hidden=true;$('main').before(tk);let tkT='';
let D=null,err=false,mine=+store.get('door-g')||0,last='';

// الحالة التي تظهر كبيرة: مفتاح اللون، العنوان، الشرح
function hero(now,t){const st=D.d===t.d?D.st:'',L=dList(D,t.d),on=L.filter(x=>!x.off),at=st?dTime(cairo(D.at).m):'',end=on.length&&t.m>on[on.length-1].m+120;
 if(st==='no')return['no','مش جاي النهاردة','حصص النهاردة ملغية. شوف ميعادك الجاي تحت.',at];
 if(end)return['off','يوم النهاردة خلص','شوف ميعادك الجاي تحت.',''];
 const l=D.late,lx=l&&l.d===t.d&&st!=='here'&&on.find(x=>dLate(D,t.d,x)&&t.m<x.m+l.n+30),lt=lx?`حصة ${GS[lx.g-1]} الساعة ${dTime(lx.m)} هتبدأ ${dTime(lx.m+l.n)}.`:'';
 if(st==='here')return['here','وصل، اتفضل ادخل','اليوم بدأ. جهّز كتابك وكارتك.',at];
 if(st==='way'){const r=D.eta?Math.ceil((D.eta-now)/60000):0;return['way','جاي في الطريق',D.eta?r>0?`هيوصل حوالي ${dTime(cairo(D.eta).m)}، يعني بعد ${span(r)}.`:'قرّب يوصل.':lt||'استنى شوية، قرّب يوصل.',at]}
 if(lt)return['way','هيتأخر '+span(l.n),lt,''];
 if(!L.length)return['off','مفيش حصص النهاردة','شوف ميعادك الجاي تحت.',''];
 if(!on.length)return['no','حصص النهاردة ملغية','شوف ميعادك الجاي تحت.',''];
 return['q','لسه ماأكدش','الصفحة بتتحدث لوحدها. أول ما يأكد هتعرف من هنا.','']}
function next(g,t){const o=[];for(let i=0;i<21&&o.length<4;i++){const d=dAdd(t.d,i);for(const x of dList(D,d))if(x.g===g&&(d!==t.d||x.m>t.m-60)&&o.length<4)o.push({...x,d,off:x.off||(d===t.d&&D.d===d&&D.st==='no')})}return o}
const dl=x=>D.d===x.d&&D.st==='here'?0:dLate(D,x.d,x);
// الشريط المتحرك أعلى الصفحة: أول ما يراه الطالب. يُرسم وحده فلا تنقطع حركته مع كل تحديث
function ticker(k,no,t,msg){const l=D.late,x=l&&!no&&!(D.d===t.d&&D.st==='here')&&dList(D,l.d).find(x=>!x.off&&dLate(D,l.d,x)),s=[x&&(l.d!==t.d||t.m<x.m+l.n+30)?`تنبيه: المستر هيتأخر ${span(l.n)} على حصة ${GS[x.g-1]} ${dayName(l.d,t.d)}، وهتبدأ ${dTime(x.m+l.n)}`:'',msg].filter(Boolean).join('   ●   ');if(s===tkT)return;tkT=s;tk.hidden=!s;tk.setAttribute('role','status');tk.innerHTML=s?`<span>${esc(s)}</span><span aria-hidden="true">${esc(s)}</span>`:'';tk.style.setProperty('--s',Math.max(9,s.length*.17)+'s')}
// إشعار الرسالة: ينزل فوق الصفحة أول ما تُفتح، ومرة أخرى لو وصلت رسالة جديدة والصفحة مفتوحة
const pp=document.createElement('dialog');pp.id='pp';pp.setAttribute('aria-labelledby','ppt');document.body.append(pp);pp.onclick=e=>{if(e.target===pp||e.target.closest('button'))pp.close()};let ppK='';
function pop(M){const k=(M.at||'')+M.t,tm=M.f?seenAt(M):'';if(ppK===k){const e=pp.querySelector('.tm strong');if(e&&tm)e.textContent=tm;return}ppK=k;
 pp.innerHTML=`<div class="ppi"><div class="pph"><img src="../me.webp" alt="" width="56" height="56"><div><b id="ppt">رسالة من مستر إبراهيم</b><span>${M.g?'لـ'+GS[M.g-1]:'دلوقتي'}</span></div></div><p class="${M.t.length<60?'xl':M.t.length<140?'lg':''}">${esc(M.t)}</p>${M.f?`<div class="tm"><span>إنت فتحت الصفحة الساعة</span><strong dir="ltr">${tm||'...'}</strong></div>`:''}<button>تمام، قريتها</button></div>`;if(!pp.open)pp.showModal()}
// وقت أول فتح للرسالة من ساعة الموقع لا ساعة الهاتف، ويُحفظ مرة واحدة
const sk=M=>'door-m-'+(M.at||M.d);let stT='';
const seenAt=M=>{const v=+store.get(sk(M));return v?new Intl.DateTimeFormat('en-US',{timeZone:'Africa/Cairo',hour:'numeric',minute:'2-digit',second:'2-digit',hour12:true}).format(v).replace(/\s*[AP]M/,''):''};
async function stamp(M){const k=sk(M);if(store.get(k)||stT===k)return;stT=k;const p=Date.now();let v=p;try{const r=await fetch('../me.webp?t='+p,{method:'HEAD',cache:'no-store',signal:AbortSignal.timeout?.(5000)}),h=Date.parse(r.headers.get('date'));if(h)v=h-(Date.now()-p)}catch{}store.set(k,v);draw()}
function draw(){const now=Date.now(),t=cairo(now);if(!D){$('main').innerHTML=`<section class="hero s-q"><p class="who">مستر إبراهيم</p><h1>${err?'مفيش نت':'لحظة واحدة'}</h1><p>${err?'اتصل بالنت وجرّب تاني.':'بنشوف جاي ولا لسه.'}</p></section>${err?'<button id="re">جرّب تاني</button>':''}`;if($('re'))$('re').onclick=load;return}
 const[k,h,s,at]=hero(now,t),L=dList(D,t.d),no=D.d===t.d&&D.st==='no',gs=[...new Set([...D.week,...D.ex].map(x=>x.g))].sort();if(mine&&!gs.includes(mine))mine=0;const N=mine?next(mine,t):[],F=N.find(x=>!x.off&&(x.d!==t.d||x.m>t.m)),wait=F&&F.d===t.d?F.m-t.m:0,M=D.msg&&D.msg.d===t.d&&(!D.msg.g||!mine||D.msg.g===mine)?D.msg:null;
 if(M?.f)stamp(M);ticker(k,no,t,'');const html=`${M?`<section class="note${M.f?' gift':''}"><b>${M.f?'أول واحد يكسب':'رسالة من المستر'}${M.g?' · '+GS[M.g-1]:''}</b><p class="${M.t.length<60?'xl':M.t.length<140?'lg':''}">${esc(M.t)}</p>${M.f?`<div class="tm"><span>إنت فتحت الصفحة الساعة</span><strong dir="ltr">${seenAt(M)||'...'}</strong></div>`:''}</section>`:''}<section class="hero s-${k}" role="status"><p class="who">مستر إبراهيم</p><h1>${h}</h1><p>${s}</p>${k==='way'?'<div class="road" aria-hidden="true"><svg class="dr" viewBox="0 0 24 34"><path d="M2 33V5a3 3 0 0 1 3-3h14a3 3 0 0 1 3 3v28z"/><circle cx="7" cy="19" r="1.8"/></svg><svg class="car" viewBox="0 0 48 26"><path d="M3 19v-6l6-2 6-8h16l8 8 6 2v6z"/><circle cx="13" cy="20" r="5"/><circle cx="36" cy="20" r="5"/></svg></div>':''}<p class="at">${err?'مفيش نت. دي آخر حالة وصلت لموبايلك.':at?'آخر تحديث الساعة '+at:''}</p></section>
 <section><h2>إنت في سنة إيه؟</h2><div class="gs">${gs.map(g=>`<button data-g="${g}" aria-pressed="${g===mine}">${GS[g-1]}</button>`).join('')}</div>
 ${mine?F?`<div class="nx"><span>حصتك الجاية</span><b>${dayName(F.d,t.d)} · ${dTime(F.m)}</b>${dl(F)?`<span class="lt">هتبدأ ${dTime(F.m+dl(F))}، المستر هيتأخر ${span(dl(F))}</span>`:''}${F.t?`<span>${esc(F.t)}</span>`:''}${wait?`<span>فاضل ${span(wait)}</span>`:''}</div>`:'<p>مفيش حصص جاية متسجلة لسنتك.</p>':'<p class="sm">اختار مرة واحدة، وموبايلك هيفتكرها.</p>'}
 ${mine&&N.length>1?`<ul>${N.filter(x=>x!==F).map(x=>`<li class="${x.off?'x':''}"><span>${dayName(x.d,t.d)}${x.t?' · '+esc(x.t):''}</span><b>${dTime(x.m)}</b>${x.off?'<em>ملغية</em>':x.d===t.d&&x.m<=t.m?'<i>ميعادها بدأ</i>':''}</li>`).join('')}</ul>`:''}</section>
 <section><h2>مواعيد النهاردة</h2>${L.length?`<ul>${L.map(x=>`<li class="${x.off||no?'x':x.g===mine?'me':''}"><span>${GS[x.g-1]}${x.t?' · '+esc(x.t):''}</span><b>${dTime(x.m)}</b>${x.off||no?'<em>ملغية</em>':dl({...x,d:t.d})?`<i class="lt">هتبدأ ${dTime(x.m+dl({...x,d:t.d}))}</i>`:x.m<=t.m?'<i>ميعادها بدأ</i>':''}</li>`).join('')}</ul>`:'<p>مفيش حصص النهاردة.</p>'}</section>
 <a class="res" href="../">اعرف نتيجتك من كارتك</a>`;
 if(M)pop(M);else if(pp.open)pp.close();if(html===last)return;last=html;$('main').innerHTML=html;document.title=h+' - مستر إبراهيم';$('main').querySelectorAll('[data-g]').forEach(b=>b.onclick=()=>{mine=+b.dataset.g;store.set('door-g',mine);draw();$('main').querySelector(`[data-g="${mine}"]`)?.focus({preventScroll:true})})}
let busy=false;async function load(){if(busy)return;busy=true;try{const r=await fetch(API+'/rest/v1/rpc/result',{method:'POST',cache:'no-store',headers:{'content-type':'application/json',apikey:KEY},body:JSON.stringify({p_id:ID}),signal:AbortSignal.timeout?.(12000)});if(!r.ok)throw 0;const x=JSON.parse(await r.json());if(!Array.isArray(x?.week))throw 0;D={off:[],ex:[],...x};err=false}catch{err=true}busy=false;draw()}
draw();load();setInterval(()=>{if(!document.hidden)load()},15000);document.addEventListener('visibilitychange',()=>{if(!document.hidden)load()});addEventListener('online',load);
})();
