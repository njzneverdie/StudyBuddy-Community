import test from 'node:test'
import {createHash,generateKeyPairSync,verify} from 'node:crypto'
import {createServer,connect} from 'node:http2'
import {once} from 'node:events'
import {createWidgetSender} from './widget-apns.mjs'
import {observeWidgetRoom} from './widget-room.mjs'
import assert from 'node:assert/strict'
import {codeForSecret, directory} from './directory.mjs'
import rules from '../StudyBuddy/Classroom/classroom.json' with {type:'json'}

const secret = '00'.repeat(32), code = codeForSecret(secret)
const origin = 'https://study-room-test.trycloudflare.com'
const request = (path, data) => new Request('https://example.test' + path, {
  method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify(data)})
function fixture() {
  const values = new Map()
  let version = 0, time = 1
  const store = {
    async getWithMetadata(key) {return values.get(key) ?? null},
    async setJSON(key, value, condition) {
      const old = values.get(key)
      if (condition.onlyIfNew ? old : old?.etag !== condition.onlyIfMatch) return {modified:false}
      values.set(key, {etag:String(++version),data:value})
      return {modified:true}
    }
  }
  const received = []
  const remote = async (url, req) => {
    assert.equal(url, origin + rules.path)
    const body = JSON.parse(req.body)
    received.push(body)
    return Response.json({seats:[],error:null})
  }
  const send = (data, path='/v1/directory') => directory(request(path, {code,...data}), store, remote, () => time)
  return {send,received,store,advance:seconds=>{time+=seconds*1000}}
}
test('the short code is derived identically in Swift and JavaScript', () => assert.equal(code, 'DPS77H2N'))
test('public route is validated before sharing, reused across leases, and closed permanently', async () => {
  const {send,received,advance} = fixture()
  assert.equal((await send({action:'resolve'})).status,404)
  const publish=()=>send({action:'publish',secret,origin})
  assert.equal((await publish()).status,200)
  assert.equal(received[0].action,'watch')
  assert.deepEqual(await (await send({action:'resolve'})).json(),{online:true})
  assert.equal((await send({action:'poll'},rules.path)).status,200)
  advance(rules.directoryLeaseSeconds + 1)
  assert.equal((await send({action:'resolve'})).status,503)
  advance(rules.directoryRecoverySeconds)
  assert.equal((await send({action:'resolve'})).status,404)
  assert.equal((await publish()).status,200)
  assert.equal((await send({action:'close',secret:'ab'.repeat(32)})).status,403)
  assert.equal((await send({action:'close',secret})).status,200)
  assert.equal((await send({action:'close',secret})).status,200)
  assert.equal((await publish()).status,409)
  assert.equal((await send({action:'watch'},rules.path)).status,404)
})
test('accepts only canonical tunnel HTTPS origins',async()=>{
  const {send,received}=fixture()
  for(const value of ['http://localhost','https://example.test','https://another.example.trycloudflare.com',origin+'/path']){
    assert.equal((await send({action:'publish',secret,origin:value})).status,400)
  }
  assert.deepEqual(received,[])
})

test('an empty-room upgrade can retain its previous guest invite until the replacement closes',async()=>{
  const {send,received,store}=fixture()
  const oldCode='33333333'
  const key=createHash('sha256').update('StudyBuddy.lookup.v1/'+oldCode).digest('hex')
  await store.setJSON(key,{closed:true,replacement:code},{onlyIfNew:true})
  assert.equal((await send({action:'publish',secret,origin})).status,200)
  assert.equal((await send({action:'watch',code:oldCode},rules.path)).status,200)
  assert.equal(received.at(-1).code,code)
  assert.equal((await send({action:'close',code:oldCode,secret})).status,403)
  await send({action:'close',secret})
  assert.equal((await send({action:'watch',code:oldCode},rules.path)).status,404)
})

test('a saved host and its alias survive long outages, renewals and relaunch until explicitly closed', async () => {
  const {send,store,received,advance} = fixture(), alias = '44444444'
  const key = createHash('sha256').update('StudyBuddy.lookup.v1/'+alias).digest('hex')
  await store.setJSON(key,{closed:true,replacement:code},{onlyIfNew:true})
  const publish = options => send({action:'publish',secret,origin,...options})
  async function checkInvites(status) {
    for (const invite of [code,alias]) {
      assert.equal((await send({action:'resolve',code:invite})).status,status)
      assert.equal((await send({action:'watch',code:invite},rules.path)).status,status)
    }
  }
  assert.equal((await publish({resumable:true})).status,200)
  assert.equal((await publish({resumable:false})).status,200)
  assert.equal((await publish()).status,200)
  advance(rules.directoryLeaseSeconds + rules.directoryRecoverySeconds + 1)
  const probes = received.length
  await checkInvites(503)
  assert.equal(received.length,probes)
  assert.equal((await publish({resumable:true})).status,200)
  await checkInvites(200)
  assert.equal((await send({action:'close',secret})).status,200)
  await checkInvites(404)
  assert.equal((await publish({resumable:true})).status,409)
})

test('legacy hosts keep the recovery deadline unless their owner publishes a JSON boolean', async () => {
  const {send,advance} = fixture()
  assert.equal((await send({action:'publish',secret,origin,resumable:'true'})).status,200)
  assert.equal((await send({action:'publish',secret:'ab'.repeat(32),origin,resumable:true})).status,403)
  assert.equal((await send({action:'watch',resumable:true},rules.path)).status,200)
  advance(rules.directoryLeaseSeconds + rules.directoryRecoverySeconds + 1)
  assert.equal((await send({action:'resolve'})).status,404)
  assert.equal((await send({action:'publish',secret,origin,resumable:true})).status,200)
  advance(rules.directoryLeaseSeconds + rules.directoryRecoverySeconds + 1)
  assert.equal((await send({action:'resolve'})).status,503)
})

// Stateful upstream is deliberately isolated: this checks directory handoff identity,
// while Verification/ClassroomHost exercises the shipping roster implementation.
test('old invite and new code share seats, daily goal, away/back and permanent leave',async()=>{
  const {store}=fixture(), oldCode='44444444'
  const key=createHash('sha256').update('StudyBuddy.lookup.v1/'+oldCode).digest('hex')
  await store.setJSON(key,{closed:true,replacement:code},{onlyIfNew:true})
  let seats=[]
  const forwarded=[]
  const remote=async(url,req)=>{
    assert.equal(url,origin+rules.path)
    const body=JSON.parse(req.body)
    assert.equal(body.code,code)
    forwarded.push(body)
    if(body.action==='join') seats=[{id:body.memberID,name:body.name,isAway:false,profile:body.profile}]
    if(body.action==='away'||body.action==='back') seats[0].isAway=body.action==='away'
    if(body.action==='leave') seats=[]
    return Response.json({seats,error:null})
  }
  const send=(invite,action,extra={},path=rules.path)=>directory(request(path,{
    code:invite,action,memberID:'11111111-1111-4111-8111-111111111111',
    credential:'isolated-member-token',sequence:1,...extra}),store,remote,()=>1)
  assert.equal((await send(code,'publish',{secret,origin},'/v1/directory')).status,200)
  assert.deepEqual(await (await send(oldCode,'resolve',{},'/v1/directory')).json(),{online:true})
  const profile={look:{fur:'cocoa',outfit:'scarf'},goal:{text:'完成今日習題',done:false,expiresAt:2000000000}}
  const joined=await (await send(oldCode,'join',{name:'隔離同學',profile})).json()
  assert.equal(joined.seats.length,1)
  assert.deepEqual(joined.seats[0].profile,profile)
  const read=async invite=>await (await send(invite,'watch')).json()
  assert.deepEqual(await read(code),joined)
  for(const [invite,action,away] of [[oldCode,'away',true],[code,'back',false],[code,'away',true],[oldCode,'back',false]]){
    assert.equal((await send(invite,action)).status,200)
    const oldView=await read(oldCode),newView=await read(code)
    assert.deepEqual(oldView,newView)
    assert.equal(oldView.seats[0].id,joined.seats[0].id)
    assert.equal(oldView.seats[0].isAway,away)
    assert.deepEqual(oldView.seats[0].profile,profile)
  }
  assert.equal((await send(oldCode,'leave')).status,200)
  assert.deepEqual((await read(code)).seats,[])
  assert.deepEqual((await read(oldCode)).seats,[])
  assert.equal((await send(code,'join',{name:'隔離同學',profile})).status,200)
  assert.deepEqual((await read(oldCode)).seats[0].profile,profile)
  assert.equal((await send(code,'leave')).status,200)
  assert.deepEqual((await read(oldCode)).seats,[])
  assert.deepEqual((await read(code)).seats,[])
  assert.equal((await send(code,'close',{secret},'/v1/directory')).status,200)
  const before=forwarded.length
  for(const invite of [oldCode,code]){
    for(const action of ['watch','join','away','back','leave']) assert.equal((await send(invite,action)).status,404)
    assert.equal((await send(invite,'resolve',{},'/v1/directory')).status,404)
  }
  assert.equal(forwarded.length,before,'closed invites must never reach host')
})

const memberA = '11111111-1111-4111-8111-111111111111'
const memberB = '22222222-2222-4222-8222-222222222222'
const tokenA = 'ab'.repeat(32), tokenB = 'cd'.repeat(32)
const widgetHeader = 'X-StudyBuddy-Widget-Token'

async function widgetFixture() {
  const {store} = fixture(), calls = [], pushes = [], rooms = new Map()
  let clock = 0, wall = 1000, deliver = async () => [], delay
  const sendPush = async tokens => { pushes.push([...tokens]); return deliver(tokens) }
  const remote = async (_, req) => {
    assert.equal(new Headers(req.headers).has(widgetHeader), false)
    assert.equal(new Headers(req.headers).has('X-StudyBuddy-Widget-Proof'),false)
    const body = JSON.parse(req.body)
    assert.equal(Object.hasOwn(body,'widgetPushToken'),false)
    calls.push(body)
    const seats = rooms.get(body.code) ?? []
    rooms.set(body.code,seats)
    const index = seats.findIndex(s => s.id === body.memberID)
    if (body.credential === 'denied') return Response.json({seats,error:'unauthorized'}, {status:403})
    if (body.action === 'join' && index === -1) seats.push({id:body.memberID,name:'test desk',isAway:false})
    if (['away','back'].includes(body.action)) seats[index].isAway = body.action === 'away'
    if (body.action === 'leave' && index !== -1) seats.splice(index,1)
    const result = Response.json({seats,serverTime:++clock})
    if (delay && body.action !== 'watch') { const paused = delay; delay = null; await paused() }
    return result
  }
  const send = async (action,options = {}) => {
    const {invite = code,token,version,proof,enabled=true,id = memberA,credential = 'x'.repeat(40),waitUntil, ...extra} = options
    const admin = ['publish','close','resolve','widgetSubscription'].includes(action)
    const req = request(admin ? '/v1/directory' : rules.path,
      action === 'widgetSubscription' ? {code:invite,action,memberID:id} : {code:invite,action,memberID:id,credential,sequence:1,...extra})
    if (token !== undefined) req.headers.set(widgetHeader,token)
    if (proof !== undefined) req.headers.set('X-StudyBuddy-Widget-Proof',proof)
    if (version !== undefined) req.headers.set('X-StudyBuddy-Widget-Version',String(version))
    return directory(req,store,remote,()=>wall,{send:enabled ? sendPush : null,waitUntil})
  }
  const raw = async (invite = code) => (await store.getWithMetadata(
    createHash('sha256').update('StudyBuddy.lookup.v1/'+invite).digest('hex'))).data
  assert.deepEqual(await (await send('publish',{secret,origin})).json(),{ok:true,widgetPush:true})
  return {send,sendPush,store,calls,pushes,rooms,raw,advance:ms=>{wall+=ms},useSender:sender=>{sendPush.configurationID=sender.configurationID; deliver=sender},onPush:fn=>{deliver=fn},delay:fn=>{delay=fn}}
}

test('authenticated join/poll enroll across aliases, pushes reflect only changes to visible desks', async () => {
  const f = await widgetFixture(), alias = '44444444'
  await f.store.setJSON(createHash('sha256').update('StudyBuddy.lookup.v1/'+alias).digest('hex'),
    {closed:true,replacement:code},{onlyIfNew:true})
  await f.send('join',{token:tokenA,invite:alias,widgetPushToken:tokenB})
  await f.send('watch',{token:tokenB})
  await f.send('poll',{credential:'denied',token:tokenB})
  await f.send('poll',{id:memberB,token:tokenB}) // success response lacking this seat
  assert.deepEqual(f.pushes,[])
  await f.send('join',{id:memberB})
  await f.send('poll',{id:memberB,token:tokenB})
  await f.send('away',{id:memberB,invite:alias})
  await f.send('away',{id:memberB})
  await f.send('back',{id:memberB})
  assert.deepEqual(f.pushes,[[tokenA],[tokenA,tokenB],[tokenA,tokenB]])
  f.rooms.get(code)[0].bubble = {text:'private sentence'}
  await f.send('watch')
  assert.equal(f.pushes.length,3)
  f.rooms.get(code)[0].isAway = true // host's automatic away or LAN action
  await f.send('watch')
  await f.send('watch')
  assert.deepEqual(f.pushes.at(-1),[tokenA,tokenB])
  assert.equal(f.pushes.length,4)
  await f.send('leave',{id:memberB})
  await f.send('leave',{id:memberB})
  assert.deepEqual(f.pushes.at(-1),[tokenA])
  assert.equal(f.pushes.length,5)
  assert.ok(!JSON.stringify(await f.raw()).includes(tokenB))
  f.rooms.get(code)[0].isAway = false // a renewal repairs a missed observation
  await f.send('publish',{secret,origin})
  assert.deepEqual(f.pushes.at(-1),[tokenA])
  assert.equal(f.pushes.length,6)
  await f.send('close',{secret})
  await f.send('close',{secret})
  assert.equal(f.pushes.length,7)
  assert.ok(!(await f.raw()).widget)
})

test('late replies and late APNs rejections cannot restore a departed or replace a rotated token', async () => {
  const f = await widgetFixture()
  await f.send('join',{token:tokenA})
  const pending = Promise.withResolvers(), reached = Promise.withResolvers()
  f.delay(() => { reached.resolve(); return pending.promise })
  const oldPoll = f.send('poll',{token:tokenA})
  await reached.promise
  await f.send('leave')
  await f.send('join',{credential:'y'.repeat(40),token:tokenB})
  pending.resolve()
  await oldPoll
  assert.ok(!JSON.stringify(await f.raw()).includes(tokenA))
  const rejection = Promise.withResolvers(), sent = Promise.withResolvers()
  f.onPush(tokens => { sent.resolve(); return tokens.includes(tokenB) ? rejection.promise : [] })
  let delivery
  const response = await f.send('away',{waitUntil:promise=>{delivery=promise}})
  assert.equal(response.status,200)
  await sent.promise
  await f.send('poll',{credential:'y'.repeat(40),token:tokenA})
  assert.deepEqual(f.pushes.at(-1),[tokenA],'carry pending refresh to the rotated token')
  rejection.resolve([{token:tokenB,unregisteredAt:1001}])
  await delivery
  assert.ok(JSON.stringify(await f.raw()).includes(tokenA))
  assert.ok(!JSON.stringify(await f.raw()).includes(tokenB))
})

test('transient errors preserve registrations, rejected tokens stay suppressed, removal and rooms are isolated', async () => {
  const f = await widgetFixture(), otherSecret = 'ff'.repeat(32), otherRoom = codeForSecret(otherSecret)
  await f.send('publish',{invite:otherRoom,secret:otherSecret,origin})
  await f.send('join',{invite:otherRoom,token:tokenB})
  await f.send('join',{token:tokenA})
  f.onPush(async () => { throw new Error('temporary network failure') })
  assert.equal((await f.send('away')).status,200)
  assert.deepEqual(f.pushes,[[tokenA]])
  f.onPush(async () => [{token:tokenA,unregisteredAt:999}])
  await f.send('back')
  assert.equal(f.pushes.length,1,'transient cooldown also coalesces newer events')
  f.advance(60_001)
  await f.send('watch')
  assert.equal(f.pushes.length,2,'a watch retries even without another visible change')
  assert.ok(JSON.stringify(await f.raw()).includes(tokenA),'older APNs timestamp')
  f.onPush(async () => [{token:tokenA,unregisteredAt:1001}])
  f.advance(120_001)
  await f.send('away')
  await f.send('poll',{token:tokenA})
  assert.ok(!JSON.stringify(await f.raw()).includes(tokenA))
  await f.send('poll',{token:tokenB})
  await f.send('poll',{token:''})
  assert.ok(!JSON.stringify(await f.raw()).includes(tokenB))
  assert.ok(JSON.stringify(await f.raw(otherRoom)).includes(tokenB))
})

test('enrollment revisions keep removal and rotation authoritative even when mobile requests arrive out of order', async () => {
  const f = await widgetFixture()
  await f.send('join',{token:'',version:9})
  await f.send('poll',{token:tokenA,version:8})
  assert.ok(!JSON.stringify(await f.raw()).includes(tokenA))
  await f.send('poll',{token:tokenB,version:11})
  await f.send('poll',{token:tokenA,version:10})
  await f.send('poll',{token:'',version:10})
  assert.ok(JSON.stringify(await f.raw()).includes(tokenB))
  assert.ok(!JSON.stringify(await f.raw()).includes(tokenA))
})

test('WidgetKit dispatch uses HTTP/2 ES256 app-topic requests and bounded token/error handling', async t => {
  assert.equal(createWidgetSender({}),null)
  const {privateKey,publicKey} = generateKeyPairSync('ec',{namedCurve:'P-256'})
  const requests = []
  const server = createServer()
  server.on('stream',(stream,headers) => {
    let body = ''
    stream.setEncoding('utf8').on('data',chunk=>{body+=chunk}).on('end',()=>{
      requests.push({headers,body:JSON.parse(body)})
      if (headers[':path'].endsWith('03')) {
        stream.respond({':status':503})
        stream.end('{"reason":"ServiceUnavailable"}')
      } else if (headers[':path'].endsWith('02')) {
        stream.respond({':status':410})
        stream.end('{"reason":"Unregistered","timestamp":123}')
      } else if (headers[':path'].endsWith('04')) {
        stream.respond({':status':429,'retry-after':'120'})
        stream.end('{"reason":"TooManyRequests"}')
      } else {
        stream.respond({':status':200})
        stream.end()
      }
    })
  })
  server.listen(0,'127.0.0.1')
  await once(server,'listening')
  t.after(()=>new Promise(done=>server.close(done)))
  const env = {WIDGET_APNS_TEAM_ID:'TESTTEAMID',WIDGET_APNS_KEY_ID:'TESTKEY123',
    WIDGET_APNS_PRIVATE_KEY:privateKey.export({type:'pkcs8',format:'pem'}),
    WIDGET_APNS_ENVIRONMENT:'sandbox'}
  const now = 1_800_000_000_000
  const dial = endpoint=>{
    assert.equal(endpoint,'https://api.sandbox.push.apple.com')
    return connect('http://127.0.0.1:'+server.address().port)
  }
  const send = createWidgetSender(env,dial,()=>now)
  assert.deepEqual(await send(['01','01','02','03','04']),[
    {token:'02',unregisteredAt:123},{token:'03',retryAfterMs:900_000},{token:'04',retryAfterMs:120_000}])
  assert.equal(requests.length,4)
  for (const {headers,body} of requests) {
    assert.equal(headers[':method'],'POST')
    assert.equal(headers['apns-topic'],'org.studybuddycommunity.StudyBuddy.pocket.push-type.widgets')
    assert.equal(headers['apns-push-type'],'widgets')
    assert.equal(headers['apns-collapse-id'],'classroom-widget-refresh')
    assert.equal(headers['apns-expiration'],String(now/1000+300))
    assert.deepEqual(body,{aps:{'content-changed':true}})
    const [head,claims,signature] = headers.authorization.slice('bearer '.length).split('.')
    const decode = value => JSON.parse(Buffer.from(value,'base64url'))
    assert.deepEqual(decode(head),{alg:'ES256',kid:'TESTKEY123'})
    assert.deepEqual(decode(claims),{iss:'TESTTEAMID',iat:now/1000})
    assert.ok(verify('sha256',Buffer.from(head+'.'+claims),{key:publicKey,dsaEncoding:'ieee-p1363'},Buffer.from(signature,'base64url')))
  }
  assert.equal(createWidgetSender({...env,WIDGET_APNS_PRIVATE_KEY:'bad'}),null)
})

test('a slow away reply after a newer back/watch cannot replay an obsolete roster', async () => {
  const f = await widgetFixture()
  await f.send('join',{token:tokenA,version:1})
  const pending = Promise.withResolvers(), reached = Promise.withResolvers()
  f.delay(() => { reached.resolve(); return pending.promise })
  const away = f.send('away')
  await reached.promise
  await f.send('back')
  await f.send('watch')
  pending.resolve()
  await away
  assert.deepEqual(f.pushes,[])
  await f.send('away')
  assert.deepEqual(f.pushes,[[tokenA]])
})

test('simultaneous enrollments survive compare-and-swap collisions and cannot reopen a closed room', async () => {
  const f = await widgetFixture()
  await Promise.all([f.send('join',{token:tokenA,version:1}),
    f.send('join',{id:memberB,token:tokenB,version:1})])
  const active = await f.raw()
  assert.deepEqual(Object.values(active.widget.members).map(m=>m.token).sort(),[tokenA,tokenB])
  const pending = Promise.withResolvers(), reached = Promise.withResolvers()
  f.delay(() => { reached.resolve(); return pending.promise })
  const late = f.send('poll',{token:tokenB,version:2})
  await reached.promise
  await f.send('close',{secret})
  pending.resolve()
  await late
  assert.ok(!(await f.raw()).widget)
  assert.equal((await f.send('watch')).status,404)
})

const proofFor = credential => createHash('sha256').update('StudyBuddy.widget.proof.v1/'+credential).digest('hex')
test('widget-only callback enrolls, rotates and revokes without reopening the phone or forwarding to the host',async()=>{
  const f = await widgetFixture(), alias='44444444', proof=proofFor('x'.repeat(40))
  await f.store.setJSON(createHash('sha256').update('StudyBuddy.lookup.v1/'+alias).digest('hex'),
    {closed:true,replacement:code},{onlyIfNew:true})
  const update = options => f.send('widgetSubscription',{invite:alias,proof,token:tokenA,version:1,...options})
  assert.equal((await update({})).status,403)
  await f.send('join',{invite:alias}) // Phone's last request; no widget was installed then.
  const stored = JSON.stringify(await f.raw())
  assert.ok(!stored.includes(proof) && !stored.includes('x'.repeat(40)))
  const calls=f.calls.length
  assert.equal((await update({proof:'0'.repeat(64)})).status,403)
  assert.equal((await update({id:memberB})).status,403)
  assert.equal((await update({token:undefined})).status,400)
  assert.equal((await update({version:0})).status,400)
  assert.deepEqual(await (await update({})).json(),{ok:true})
  assert.equal(f.calls.length,calls)
  await f.send('join',{id:memberB})
  assert.deepEqual(f.pushes.at(-1),[tokenA])
  await f.send('away',{id:memberA}) // Away is still a member.
  await update({version:2,token:tokenB})
  await update({version:1})
  await f.send('back',{id:memberB})
  await f.send('away',{id:memberB})
  assert.deepEqual(f.pushes.at(-1),[tokenB])
  assert.equal((await update({version:3,enabled:false})).status,503)
  assert.deepEqual(await (await update({version:4,enabled:false,token:'clear'})).json(),{ok:true})
  assert.ok(!JSON.stringify(await f.raw()).includes(tokenB))
  await update({version:3})
  assert.ok(!JSON.stringify(await f.raw()).includes(tokenA))
  const otherSecret = 'ff'.repeat(32), other = codeForSecret(otherSecret)
  await f.send('publish',{invite:other,secret:otherSecret,origin})
  assert.equal((await update({invite:other})).status,403)
  await f.send('leave')
  assert.equal((await update({version:5})).status,403)
  await f.send('join',{credential:'y'.repeat(40)})
  assert.equal((await update({version:6})).status,403)
  await f.send('close',{secret})
  assert.equal((await update({version:7})).status,404)
})

test('pending scoped callback cannot restore a departed seat; zero-token grants expire with the roster/lease',async()=>{
  const f = await widgetFixture(), proof=proofFor('x'.repeat(40))
  const callback = () => f.send('widgetSubscription',{token:tokenA,version:1,proof})
  await f.send('join')
  f.rooms.set(code,[]) // Direct host/LAN departure prior to extension enrollment.
  await f.send('watch')
  assert.equal((await callback()).status,403)
  await f.send('join')
  const reached = Promise.withResolvers(), resume = Promise.withResolvers()
  const write = f.store.setJSON
  f.store.setJSON = async (key,value,opts)=>{
    if (JSON.stringify(value).includes(tokenA)) { reached.resolve(); await resume.promise }
    return write(key,value,opts)
  }
  const late = callback()
  await reached.promise
  await f.send('leave')
  resume.resolve()
  assert.equal((await late).status,403)
  assert.ok(!JSON.stringify(await f.raw()).includes(tokenA))
  await f.send('join')
  f.advance((rules.directoryLeaseSeconds+1)*1000)
  assert.notEqual((await callback()).status,200)
})

test('abandoned dispatch claim is reclaimed on an unchanged roster, with one in-flight retry per seat',async()=>{
  const f = await widgetFixture()
  await f.send('join',{token:tokenA,version:1})
  f.rooms.get(code)[0].isAway = true
  const key=createHash('sha256').update('StudyBuddy.lookup.v1/'+code).digest('hex')
  const room = await f.store.getWithMetadata(key)
  const response = {seats:f.rooms.get(code),serverTime:room.data.widget.time+0.1}
  const neverStarted = await observeWidgetRoom({store:f.store,key,room,data:{action:'watch'},token:null,
    response,watch:async()=>({status:200,parsed:response}),send:f.sendPush,now:()=>1000})
  assert.equal(typeof neverStarted,'function') // Simulate worker loss immediately after its CAS.
  await f.send('watch')
  assert.deepEqual(f.pushes,[])
  f.advance(30_001)
  f.onPush(async tokens=>tokens.map(token=>({token,retryAfterMs:60_000})))
  await Promise.all([f.send('watch'),f.send('watch')])
  assert.deepEqual(f.pushes,[[tokenA]])
  f.advance(60_001)
  await f.send('watch')
  assert.equal(f.pushes.length,2)
  f.advance(119_000)
  await f.send('watch')
  assert.equal(f.pushes.length,2)
  f.advance(1001)
  f.onPush(async()=>[])
  await Promise.all([f.send('watch'),f.send('watch')])
  assert.equal(f.pushes.length,3)
  await neverStarted()
  await f.send('watch')
  assert.equal(f.pushes.length,3)
})

test('provider configuration errors preserve enrollment and resume at the same roster after repair',async t=>{
  const {privateKey} = generateKeyPairSync('ec',{namedCurve:'P-256'})
  const env={WIDGET_APNS_TEAM_ID:'TESTTEAMID',WIDGET_APNS_KEY_ID:'TESTKEY123',
    WIDGET_APNS_PRIVATE_KEY:privateKey.export({type:'pkcs8',format:'pem'}),WIDGET_APNS_ENVIRONMENT:'sandbox'}
  let status=200, reason, requests
  const server=createServer()
  server.on('stream',(stream,headers)=>{
    stream.resume().on('end',()=>{
      requests.push(headers.authorization)
      stream.respond({':status':status})
      stream.end(status===200 ? '' : JSON.stringify({reason}))
    })
  })
  server.listen(0,'127.0.0.1')
  await once(server,'listening')
  t.after(()=>new Promise(done=>server.close(done)))
  const dial=()=>connect('http://127.0.0.1:'+server.address().port)
  for (const [errorCode,errorReason,repair] of [
    [400,'BadDeviceToken',{WIDGET_APNS_ENVIRONMENT:'production'}],
    [400,'DeviceTokenNotForTopic',{WIDGET_APNS_APP_BUNDLE_ID:'com.example.repaired'}],
    [403,'InvalidProviderToken',{WIDGET_APNS_KEY_ID:'OTHERKEY12'}],
    [403,'Forbidden',{WIDGET_APNS_CONFIGURATION_REVISION:'2'}],
    [410,'Unregistered',{WIDGET_APNS_CONFIGURATION_REVISION:'3'}] // Missing revocation timestamp.
  ]) {
    const f=await widgetFixture()
    requests=[]
    status=errorCode; reason=errorReason
    f.useSender(createWidgetSender(env,dial))
    await f.send('join',{token:tokenA,version:1})
    await f.send('away')
    assert.equal(requests.length,1)
    await f.send('watch')
    await f.send('back')
    await f.send('poll',{token:tokenA,version:1})
    assert.equal(requests.length,1,'do not replay an unchanged rejected configuration')
    assert.ok(JSON.stringify(await f.raw()).includes(tokenA))
    status=200
    f.useSender(createWidgetSender({...env,...repair},dial))
    await Promise.all([f.send('watch'),f.send('watch')])
    await f.send('watch')
    assert.equal(requests.length,2,'the corrected configuration sends the pending refresh once')
  }
  const f=await widgetFixture()
  requests=[]; status=403; reason='ExpiredProviderToken'
  f.useSender(createWidgetSender(env,dial))
  await f.send('join',{token:tokenA,version:1})
  await f.send('away')
  await f.send('watch')
  assert.equal(requests.length,1)
  status=200; f.advance(60_001)
  await f.send('watch')
  assert.equal(requests.length,2)
  assert.notEqual(requests[0],requests[1],'expired provider JWT was regenerated')
})

test('a peer going away before APNs acknowledges their join triggers one immediate follow-up',async()=>{
  const f = await widgetFixture()
  await f.send('join',{token:tokenA,version:1})
  const received = Promise.withResolvers(), acknowledge = Promise.withResolvers()
  const observed = []
  f.onPush(async ()=>{
    observed.push(f.rooms.get(code).find(seat=>seat.id===memberB).isAway)
    if (observed.length === 1) {
      received.resolve()
      await acknowledge.promise
    } else if (observed.length === 2) {
      // Even if state changes during the follow-up, this worker must stop after two sends.
      await f.send('back',{id:memberB})
    }
    return []
  })
  let work
  await f.send('join',{id:memberB,waitUntil:promise=>{work=promise}})
  await received.promise
  await f.send('away',{id:memberB})
  assert.deepEqual(observed,[false])
  acknowledge.resolve()
  await work
  assert.deepEqual(observed,[false,true],'the away refresh did not need a later watch or lease renewal')
  await f.send('watch')
  assert.deepEqual(observed,[false,true,false],'the third change remained recoverable')
  await f.send('watch')
  assert.equal(observed.length,3)
})
