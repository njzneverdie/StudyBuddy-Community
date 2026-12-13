import assert from 'node:assert/strict'
import {spawn} from 'node:child_process'
import {createHash, generateKeyPairSync, randomBytes, randomUUID, verify} from 'node:crypto'
import {once} from 'node:events'
import {readFileSync} from 'node:fs'
import {connect, createSecureServer} from 'node:http2'
import {createInterface} from 'node:readline'
import {directory} from '../../ClassroomDirectory/directory.mjs'
import {createWidgetSender} from '../../ClassroomDirectory/widget-apns.mjs'
import rules from '../../StudyBuddy/Classroom/classroom.json' with {type:'json'}

// Only the Apple endpoint and Netlify storage are substitutes. Use the shipping
// host, room actions, gateway, signer and a real HTTP/2 request on loopback.
const host = spawn(process.argv[2], {stdio:['ignore', 'pipe', 'inherit']})
const lines = createInterface({input:host.stdout})
const ca = readFileSync(process.argv[4])
const apple = createSecureServer({key:readFileSync(process.argv[3]),cert:ca})
const token = randomBytes(32).toString('hex')
const rotatedToken = randomBytes(32).toString('hex')
const {privateKey,publicKey} = generateKeyPairSync('ec', {namedCurve:'prime256v1'})
const pushes = []

apple.on('stream', (stream,headers) => {
  assert.equal(stream.session.socket.alpnProtocol,'h2')
  let body = ''
  stream.setEncoding('utf8')
  stream.on('data', part => { body += part })
  stream.on('end', () => {
    pushes.push({headers,body,at:performance.now()})
    stream.respond({':status':200})
    stream.end()
  })
})

try {
  const [ready] = await once(lines,'line')
  const [port,code] = ready.split(' ')
  apple.listen(0,'127.0.0.1')
  await once(apple,'listening')
  const sender = createWidgetSender({
    WIDGET_APNS_TEAM_ID:'TESTTEAM01', WIDGET_APNS_KEY_ID:'TESTKEY001',
    WIDGET_APNS_ENVIRONMENT:'sandbox',
    WIDGET_APNS_PRIVATE_KEY:privateKey.export({format:'pem',type:'pkcs8'})
  }, endpoint => {
    assert.equal(endpoint,'https://api.sandbox.push.apple.com')
    return connect('https://127.0.0.1:' + apple.address().port,{ca,servername:'localhost'})
  })
  assert.equal(typeof sender,'function')
  const origin = 'https://isolated.' + rules.tunnelDomain
  const roomKey = createHash('sha256').update('StudyBuddy.lookup.v1/' + code).digest('hex')
  let record = {etag:'1',data:{origin,expiresAt:Date.now()+600000,owner:'fixture'}}
  let rev = 1
  const store = {
    async getWithMetadata(key) {
      assert.equal(key,roomKey)
      return structuredClone(record)
    },
    async setJSON(key,value,condition) {
      assert.equal(key,roomKey)
      if (condition.onlyIfMatch !== record.etag) return {modified:false}
      record = {etag:String(++rev),data:structuredClone(value)}
      return {modified:true}
    }
  }
  const forward = (url, options) => {
    assert.equal(url,origin + rules.path)
    assert.doesNotMatch(JSON.stringify(options),new RegExp(token+'|'+rotatedToken,'i'))
    assert.doesNotMatch(JSON.stringify(options),/widgetSubscription|x-studybuddy-widget-proof/i)
    return fetch('http://127.0.0.1:' + port + rules.path,options)
  }
  const inFlight = []
  const peer = name => ({memberID:randomUUID(),credential:randomBytes(32).toString('hex'),name})
  const me = peer('Widget reader'), friend = peer('Test friend')
  async function request(who,action,sequence,enroll = false) {
    const headers = {'content-type':'application/json'}
    if (enroll) {
      headers['x-studybuddy-widget-token'] = token
      headers['x-studybuddy-widget-version'] = '1'
    }
    const req = new Request('https://directory.test' + rules.path,{
      method:'POST',headers,body:JSON.stringify({...who,code,action,sequence})
    })
    const response = await directory(req,store,forward,Date.now,{
      send:sender,waitUntil:task => inFlight.push(task)
    })
    assert.equal(response.status,200)
    const payload = await response.json()
    assert.ok(!payload.error)
    await Promise.all(inFlight.splice(0))
    return payload.seats
  }
  await request(me,'join',1,true)
  // WidgetKit may rotate its token while the user stays on the Home Screen.
  // The extension has a subscription-only proof. It cannot join or modify seats.
  const proof = createHash('sha256').update('StudyBuddy.widget.proof.v1/'+me.credential).digest('hex')
  async function configureWidget(newToken, version, suppliedProof = proof) {
    const response = await directory(new Request('https://directory.test/v1/directory', {
      method:'POST',
      headers:{'content-type':'application/json','x-studybuddy-widget-proof':suppliedProof,
        'x-studybuddy-widget-token':newToken,'x-studybuddy-widget-version':String(version)},
      body:JSON.stringify({action:'widgetSubscription',code,memberID:me.memberID})
    }),store,forward,Date.now,{send:sender,waitUntil:task => inFlight.push(task)})
    await Promise.all(inFlight.splice(0))
    return response
  }
  assert.equal((await configureWidget(rotatedToken,2)).status,200)
  assert.ok((await configureWidget(token,99,randomBytes(32).toString('hex'))).status >= 400)
  const observer = {memberID:randomUUID(),credential:''}
  for (const [index,action] of ['join','away'].entries()) {
    const start = performance.now()
    await request(friend, action, index+1)
    assert.equal(pushes.length,index+1)
    const sent = pushes[index]
    assert.equal(sent.headers['apns-push-type'],'widgets')
    assert.equal(sent.headers[':path'],'/3/device/'+rotatedToken)
    assert.equal(sent.headers['apns-topic'],'org.studybuddycommunity.StudyBuddy.pocket.push-type.widgets')
    assert.deepEqual(JSON.parse(sent.body),{aps:{'content-changed':true}})
    const [head,payload,sig] = sent.headers.authorization.slice('bearer '.length).split('.')
    assert.equal(verify('sha256',Buffer.from(head+'.'+payload),{key:publicKey,dsaEncoding:'ieee-p1363'},Buffer.from(sig,'base64url')),true)
    const seats = await request(observer,'watch',0)
    assert.equal(seats.length,2)
    const count = seats.filter(s => s.id.toLowerCase() !== me.memberID && !s.isAway).length
    assert.equal(count,1-index)
    assert.equal(pushes.length,index+1)
    console.log('PASS',action,'generated one signed HTTP/2 hint in',Math.round(sent.at-start),'ms on loopback; authoritative peer count',count)
  }
  assert.equal((await configureWidget('clear',3)).status,200)
  await request(friend,'back',3)
  assert.equal(pushes.length,2)
  console.log('PASS WidgetKit token rotation and removal without reopening the iPhone app')
  assert.equal((await configureWidget(token,4)).status,200)
  await request(me,'leave',2)
  assert.ok((await configureWidget(rotatedToken,5)).status >= 400)
  await request(friend,'away',4)
  assert.equal(pushes.length,2)
  console.log('PASS permanently departed phone receives no subsequent hint')
} finally {
  lines.close()
  host.kill()
  apple.close()
}
