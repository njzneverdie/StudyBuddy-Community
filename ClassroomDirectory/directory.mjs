import { createHash } from 'node:crypto'
import {observeWidgetRoom, updateWidgetSubscription, widgetTokens} from './widget-room.mjs'
import rules from '../StudyBuddy/Classroom/classroom.json' with {type: 'json'}

const publicHeaders = {'cache-control': 'no-store', 'x-content-type-options': 'nosniff'}
const reply = (value, status = 200) => Response.json(value, {status, headers: publicHeaders})
const error = (reason, status) => reply({error: reason, seats: []}, status)
const hash = value => createHash('sha256').update(value).digest()
const tunnelSuffix = '.' + rules.tunnelDomain
const validCode = code => typeof code === 'string' && code.length === rules.codeLength &&
  [...code].every(character => rules.alphabet.includes(character))
const recordKey = code => hash('StudyBuddy.lookup.v1/' + code).toString('hex')

export function codeForSecret(secret) {
  return Array.from(hash('StudyBuddy.room.v1/' + secret).subarray(0, rules.codeLength),
    byte => rules.alphabet[byte % rules.alphabet.length]).join('')
}

function allowedOrigin(candidate) {
  if (typeof candidate !== 'string') return false
  try {
    const url = new URL(candidate)
    const label = url.hostname.slice(0, -tunnelSuffix.length)
    return candidate === url.origin && url.protocol === 'https:' && url.hostname.endsWith(tunnelSuffix)
      && /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label)
  } catch { return false }
}

async function readLimited(stream, limit) {
  if (!stream) throw new Error('missing body')
  const reader = stream.getReader(), chunks = []
  let count = 0
  try {
    for (;;) {
      const {value, done} = await reader.read()
      if (done) break
      count += value.length
      if (count > limit) throw new Error('body too large')
      chunks.push(value)
    }
    return Buffer.concat(chunks, count).toString('utf8')
  } finally { await reader.cancel().catch(() => {}) }
}

export async function directory(req, store, fetchRemote = fetch, now = Date.now, widgets = {}) {
  if (req.method !== 'POST') return error('methodNotAllowed', 405)
  if (!req.headers.get('content-type')?.toLowerCase().startsWith('application/json')) return error('invalidRequest', 415)
  let data, body
  try { body = await readLimited(req.body, rules.maxBodyBytes); data = JSON.parse(body) }
  catch { return error('invalidRequest', 400) }
  if (!data || !validCode(data.code)) return error('invalidRoom', 404)
  if (Object.hasOwn(data, 'widgetPushToken') || Object.hasOwn(data, 'widgetPushProof')) {
    delete data.widgetPushProof
    delete data.widgetPushToken
    body = JSON.stringify(data)
  }
  const widgetToken = req.headers.get('x-studybuddy-widget-token')
  const token = widgetToken === 'clear' ? '' : widgetToken
  const revision = Number(req.headers.get('x-studybuddy-widget-version'))
  const version = Number.isSafeInteger(revision) && revision > 0 ? revision : undefined
  const route = new URL(req.url).pathname
  const key = recordKey(data.code)
  const admin = route === '/v1/directory' && ['publish','close'].includes(data.action)
  if (admin && (typeof data.secret !== 'string' || !/^[a-f0-9]{64}$/.test(data.secret) ||
      codeForSecret(data.secret) !== data.code)) return error('unauthorized', 403)
  const owner = admin ? hash(data.secret).toString('hex') : null

  async function forward(origin, payload) {
    const upstream = await fetchRemote(origin + rules.path, {method: 'POST', redirect: 'error',
      signal: AbortSignal.timeout(rules.directoryRequestSeconds * 1000),
      headers: {'content-type':'application/json'}, body: payload})
    if (!upstream.headers.get('content-type')?.includes('application/json')) throw new Error('upstream offline')
    const wire = await readLimited(upstream.body, rules.maxBodyBytes)
    const parsed = JSON.parse(wire)
    if (!Array.isArray(parsed?.seats)) throw new Error('invalid upstream')
    return {wire, parsed, status: upstream.status}
  }
  const watch = origin => forward(origin, JSON.stringify({code:data.code,
    memberID:'00000000-0000-4000-8000-000000000000',credential:'',action:'watch',sequence:0}))
  async function background(task) {
    // APNs and its subscription bookkeeping are best effort; the host action has succeeded.
    const handled = task.catch(() => {})
    if (widgets.waitUntil) widgets.waitUntil(handled)
    else await handled
  }
  async function observe(room, parsed, detachDelivery = false) {
    const deliver = await observeWidgetRoom({store,key:recordKey(data.code),room,data,token,version,
      response:parsed,watch:()=>watch(room.data.origin),send:widgets.send,now})
    if (deliver) await (detachDelivery ? background(deliver()) : deliver())
  }
  try {
    let current = await store.getWithMetadata(key, {type:'json', consistency:'strong'})
    if (admin) {
      let probe
      for (let attempt = 0; attempt < 8; attempt++) {
        if (current && (current.data.owner !== owner || current.data.closed)) {
          if (current.data.closed && current.data.owner === owner && data.action === 'close') return reply({ok:true})
          return error('conflict', 409)
        }
        let value = {owner,closed:true}
        if (data.action === 'publish') {
          if (!allowedOrigin(data.origin)) return error('invalidRequest', 400)
          probe ??= await watch(data.origin)
          if (probe.status !== 200 || probe.parsed.error) return error('temporarilyUnavailable', 503)
          value = {...current?.data, owner, origin:data.origin, expiresAt:now() + rules.directoryLeaseSeconds * 1000}
          // A saved host can return after any outage. Later lease renewals retain that promise.
          if (data.resumable === true) value.resumable = true
        }
        const condition = current ? {onlyIfMatch:current.etag} : {onlyIfNew:true}
        const {modified} = await store.setJSON(key,value,condition)
        if (!modified) { current = await store.getWithMetadata(key,{type:'json',consistency:'strong'}); continue }
        if (data.action === 'close') {
          const tokens = widgetTokens(current?.data,widgets.send?.configurationID)
          if (widgets.send && tokens.length) await background(widgets.send(tokens))
          return reply({ok:true})
        }
        if (widgets.send && value.widget) {
          await background(store.getWithMetadata(key,{type:'json',consistency:'strong'}).then(renewed => {
            if (renewed?.data.origin === data.origin) return observe(renewed,probe.parsed)
          }))
        }
        return reply(widgets.send ? {ok:true,widgetPush:true} : {ok:true})
      }
      return error('tryAgain',409)
    }
    // A service owner can preserve an existing invitation when replacing an empty room.
    // Public writes cannot create these records. Follow exactly one handoff, only for guests.
    if (current?.data.closed && validCode(current.data.replacement)) {
      data.code = current.data.replacement
      body = JSON.stringify(data)
      current = await store.getWithMetadata(recordKey(data.code), {type:'json', consistency:'strong'})
    }
    if (!current || current.data.closed) return error('invalidRoom', 404)
    if (current.data.expiresAt <= now()) {
      // A temporarily offline host can republish the same room and recover all desks.
      const recoverable = current.data.resumable === true ||
        now() - current.data.expiresAt < rules.directoryRecoverySeconds * 1000
      return recoverable ? error('temporarilyUnavailable', 503) : error('invalidRoom', 404)
    }
    if (route === '/v1/directory' && data.action === 'widgetSubscription') {
      const status = await updateWidgetSubscription({store,key:recordKey(data.code),room:current,data,token,version,
        proof:req.headers.get('x-studybuddy-widget-proof'),enabled:Boolean(widgets.send),now})
      if (status === 200) return reply({ok:true})
      return error(({400:'invalidRequest',403:'unauthorized',404:'invalidRoom',409:'tryAgain',
        503:'temporarilyUnavailable'})[status],status)
    }
    if (route === '/v1/directory' && data.action === 'resolve') return reply({online:true})
    if (route !== rules.path || !['watch','join','poll','away','back','leave','pairing','claimSpeaker','say','profile','studyPulse'].includes(data.action))
      return error('invalidRequest', 400)
    const remote = await forward(current.data.origin, body)
    const revoking = current.data.widget && (data.action === 'leave' || token === '')
    if ((widgets.send || revoking) && remote.status === 200 && !remote.parsed.error) {
      if (['join','poll','leave'].includes(data.action)) {
        // Complete the grant/revocation before the phone initiates an extension callback.
        // A failed ancillary write must still preserve the host's authoritative response.
        await observe(current,remote.parsed,true).catch(() => {})
      } else await background(observe(current,remote.parsed))
    }
    return new Response(remote.wire, {status:remote.status, headers:{...publicHeaders, 'content-type':'application/json'}})
  } catch { return error('temporarilyUnavailable', 503) }
}
