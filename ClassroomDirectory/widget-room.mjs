import {createHash,randomUUID,timingSafeEqual} from 'node:crypto'
import rules from '../StudyBuddy/Classroom/classroom.json' with {type:'json'}

const fingerprint = value => createHash('sha256').update(value).digest('hex')
const validToken = value => typeof value === 'string' && (value === '' || /^(?:[a-f\d]{2}){1,256}$/i.test(value))
const proofHash = credential => fingerprint(fingerprint('StudyBuddy.widget.proof.v1/' + credential))
const seatKey = id => fingerprint(id.toLowerCase())
const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i
export const widgetTokens = (room, configurationID) => Object.values(room?.widget?.members ?? {})
  .filter(member => !member.pending?.blockedConfiguration || member.pending.blockedConfiguration !== configurationID)
  .map(member => member.token).filter(Boolean)
const read = (store, key) => store.getWithMetadata(key, {type:'json',consistency:'strong'})

function snapshot(response) {
  if (!Number.isFinite(response?.serverTime) || response.error || !Array.isArray(response.seats) ||
      response.seats.length > rules.maxSeats) return null
  const desks = [], ids = []
  for (const seat of response.seats) {
    if (!seat || typeof seat.id !== 'string' || !uuid.test(seat.id) || typeof seat.isAway !== 'boolean') return null
    const id = seatKey(seat.id)
    ids.push(id)
    desks.push([id,seat.name,seat.isAway,seat.profile?.look?.fur ?? null,seat.profile?.look?.outfit ?? null])
  }
  return {ids, time:response.serverTime, digest:fingerprint(JSON.stringify(desks))}
}

function registration(data, token, version, view, enabled) {
  if (!['join','poll','leave'].includes(data.action) || typeof data.memberID !== 'string' || !uuid.test(data.memberID) ||
      typeof data.credential !== 'string' || !/^[!-~]{32,128}$/.test(data.credential)) return null
  const id = seatKey(data.memberID)
  const owner = {id,proofHash:proofHash(data.credential),legacyOwner:fingerprint(data.credential),time:view.time}
  if (data.action === 'leave') return view.ids.includes(id) ? null : {...owner,left:true}
  if (!view.ids.includes(id)) return null
  return {...owner,enabled,token:validToken(token) ? token.toLowerCase() : null,version}
}

function subscription(member, token, version, edited, now) {
  if (token === null) return member
  if (member.version && (!version || version <= member.version)) return member
  if (!version && edited < member.edited) return member
  if (!version && (token === (member.token ?? '') || fingerprint(token) === member.rejected)) return member
  const next = {since:member.since,proofHash:member.proofHash,edited,version}
  if (token) {
    Object.assign(next,{token,registeredAt:now})
    // Transfer the latest unsent refresh to a rotated token, dropping the old token's claim.
    if (member.pending) next.pending = {digest:member.pending.digest}
  }
  return next
}

function enrolled(member, reg, now) {
  if (reg.time <= (member.since ?? -Infinity)) return member
  const sameOwner = member.proofHash === reg.proofHash || member.owner === reg.legacyOwner
  if (reg.left) return sameOwner && reg.time >= member.edited ? {since:reg.time} : member
  if (!reg.enabled && (!sameOwner || reg.token !== '')) return member
  if (!sameOwner) {
    if (reg.time < (member.edited ?? -Infinity)) return member
    member = {since:member.since,proofHash:reg.proofHash,edited:reg.time}
  } else if (!member.proofHash) {
    member = {...member,proofHash:reg.proofHash}
    delete member.owner
  }
  return subscription(member,reg.token,reg.version,reg.time,now)
}

// A proof can only edit the widget subscription of a host-confirmed seat. The
// callback never contacts the host and cannot create a membership or read desks.
export async function updateWidgetSubscription({store,key,room,data,token,version,proof,enabled,now}) {
  if (!validToken(token) || !version || typeof data.memberID !== 'string' || !uuid.test(data.memberID)) return 400
  if (!/^[a-f\d]{64}$/.test(proof ?? '')) return 403
  const id = seatKey(data.memberID), digest = Buffer.from(fingerprint(proof),'hex')
  for (let attempt = 0; attempt < 8; attempt++) {
    if (!room || room.data.closed || room.data.expiresAt <= now()) return 404
    const previous = room.data.widget, member = previous?.members[id]
    if (!/^[a-f\d]{64}$/.test(member?.proofHash ?? '') || !timingSafeEqual(digest,Buffer.from(member.proofHash,'hex'))) return 403
    if (!enabled && token) return 503
    const next = subscription(member,token.toLowerCase(),version,member.edited,now())
    if (next === member) return 200
    const widget = {...previous,members:{...previous.members,[id]:next}}
    if ((await store.setJSON(key,{...room.data,widget},{onlyIfMatch:room.etag})).modified) return 200
    room = await read(store,key)
  }
  return 409
}

function merge(previous, view, reg, now) {
  const newer = !previous || view.time > previous.time
  const members = newer ? Object.fromEntries(view.ids.map(id => [id,
    previous?.members[id] ?? (previous ? {since:previous.time} : {})])) : {...previous.members}
  if (reg && members[reg.id]) members[reg.id] = enrolled(members[reg.id],reg,now)
  return {time:newer ? view.time : previous.time, digest:newer ? view.digest : previous.digest, members}
}

// CAS the same record as lease renewal/close, so a late observation cannot
// recreate a closed room. Recheck changed rosters at the host before committing:
// an unchanged watch may have seen a newer state without needing a blob write.
export async function observeWidgetRoom({store,key,room,data,token,version,response,watch,send,now}) {
  let view = snapshot(response)
  if (!view) return
  const reg = registration(data, token, version, view, Boolean(send))
  const origin = room.data.origin
  for (let attempt = 0; attempt < 8; attempt++) {
    if (!room || room.data.closed || room.data.origin !== origin) return
    const previous = room.data.widget
    if (!previous && !reg) return
    if (!reg && !Object.keys(previous.members).length) return
    if ((!previous && reg?.token) || (previous && view.time >= previous.time && view.digest !== previous.digest)) {
      const latest = await watch()
      if (latest.status !== 200) return
      view = snapshot(latest.parsed)
      if (!view) return
    }
    const next = merge(previous, view, reg, now())
    const recipients = claimDeliveries(previous,next,send,now())
    if (previous?.digest === next.digest && JSON.stringify(previous.members) === JSON.stringify(next.members)) return
    const {modified} = await store.setJSON(key, {...room.data, widget:next}, {onlyIfMatch:room.etag})
    if (!modified) { room = await read(store,key); continue }
    if (recipients.length) return () => deliverClaim(store,key,recipients,send,now)
    return
  }
}

// Store the refresh intention in the same CAS as the roster digest. Each desk has
// at most one pending digest and one expiring claim, including across cold starts.
function claimDeliveries(previous, next, send, now) {
  const recipients = []
  const changed = previous && previous.digest !== next.digest
  for (const [id,member] of Object.entries(next.members)) {
    if (!send || !member.token) continue
    let pending = member.pending
    if (changed && member.token === previous.members[id]?.token) pending = {...pending,digest:next.digest}
    if (!pending) continue
    const repaired = pending.blockedConfiguration && pending.blockedConfiguration !== send.configurationID
    const blocked = pending.blockedConfiguration && !repaired
    if (!blocked && !(pending.leaseUntil > now) && (repaired || !(pending.retryAt > now))) {
      pending = reserve(id,member.token,pending,now,recipients)
    }
    if (pending !== member.pending) next.members[id] = {...member,pending}
  }
  return recipients
}

function reserve(id, token, pending, now, recipients) {
  const claim = randomUUID()
  const leased = {...pending,claim,leaseUntil:now + 30_000}
  delete leased.blockedConfiguration
  delete leased.retryAt
  recipients.push({id,token,claim,digest:pending.digest})
  return leased
}

async function deliverClaim(store,key,recipients,send,now,allowFollowUp = true) {
  // The member may have left or rotated its token after the claim was written.
  const latest = (await read(store,key))?.data
  if (!latest || latest.closed || latest.expiresAt <= now()) return
  const active = recipients.filter(({id,token,claim}) => {
    const member = latest.widget?.members[id]
    return member?.token === token && member.pending?.claim === claim && member.pending.leaseUntil > now()
  })
  if (!active.length) return
  const tokens = active.map(({token}) => token)
  let failures
  try { failures = await send(tokens) ?? [] }
  catch { failures = tokens.map(token => ({token,retryAfterMs:60_000})) }
  for (let attempt = 0; attempt < 8; attempt++) {
    const room = await read(store,key), previous = room?.data.widget
    if (!previous || room.data.closed) return
    const members = {...previous.members}, followUp = []
    let modified = false
    for (const {id,token,claim,digest} of active) {
      if (members[id]?.token !== token || members[id].pending?.claim !== claim) continue
      const member = {...members[id]}, pending = {...member.pending}
      const failure = failures.find(result => result.token === token)
      delete pending.claim
      delete pending.leaseUntil
      if (!failure) {
        if (pending.digest === digest) delete member.pending
        else if (allowFollowUp) member.pending = reserve(id,token,{digest:pending.digest},now(),followUp)
        else member.pending = {digest:pending.digest}
      } else if (Number.isFinite(failure.unregisteredAt) && failure.unregisteredAt >= member.registeredAt) {
        member.rejected = fingerprint(token)
        delete member.token
        delete member.registeredAt
        delete member.pending
      } else if (failure.blockedConfiguration) {
        member.pending = {...pending,blockedConfiguration:failure.blockedConfiguration}
      } else {
        const attempts = Math.min(7,(pending.attempts ?? 0) + 1)
        const delay = Math.max(failure.retryAfterMs ?? 60_000, Math.min(3_600_000,60_000 * 2 ** (attempts - 1)))
        member.pending = {...pending,attempts,retryAt:now() + delay}
      }
      members[id] = member
      modified = true
    }
    if (!modified) return
    const result = await store.setJSON(key,{...room.data,widget:{...previous,members}},{onlyIfMatch:room.etag})
    if (!result.modified) continue
    // A newer change arrived while APNs was replying. Reserve its latest digest in
    // the acknowledgement CAS and send one further batch within this worker's lifetime.
    if (followUp.length) await deliverClaim(store,key,followUp,send,now,false)
    return
  }
}
