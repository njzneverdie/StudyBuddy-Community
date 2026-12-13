import {createHash, createPrivateKey, createPublicKey, sign} from 'node:crypto'
import {connect} from 'node:http2'

const expirationSeconds = 300
const body = JSON.stringify({aps:{'content-changed':true}})
const encode = value => Buffer.from(JSON.stringify(value)).toString('base64url')

// One HTTP/2 session per fanout (at most one stream per desk). A bad TLS connection,
// hung response or transient APNs error must leave working subscriptions intact.
export function createWidgetSender(env = process.env, dial = connect, now = Date.now) {
  const {WIDGET_APNS_TEAM_ID:team, WIDGET_APNS_KEY_ID:kid, WIDGET_APNS_PRIVATE_KEY:pem,
    WIDGET_APNS_ENVIRONMENT:environment} = env
  if (!/^[A-Z0-9]{10}$/.test(team ?? '') || !/^[A-Z0-9]{10}$/.test(kid ?? '') ||
      !pem || !['sandbox','production'].includes(environment)) return null
  let key
  try {
    key = createPrivateKey(pem.replaceAll('\\n', '\n'))
    if (key.asymmetricKeyDetails?.namedCurve !== 'prime256v1') return null
  } catch { return null }
  const endpoint = environment === 'sandbox' ? 'https://api.sandbox.push.apple.com' : 'https://api.push.apple.com'
  const bundle = env.WIDGET_APNS_APP_BUNDLE_ID || 'org.studybuddycommunity.StudyBuddy.pocket'
  if (!/^[a-z\d-]+(?:\.[a-z\d-]+)+$/i.test(bundle)) return null
  let jwt, issued = 0

  async function send(tokens) {
    if (!tokens.length) return []
    const iat = Math.floor(now() / 1000)
    if (!jwt || iat - issued >= 3000 || iat < issued) {
      const unsigned = encode({alg:'ES256',kid}) + '.' + encode({iss:team,iat})
      jwt = unsigned + '.' + sign('sha256', Buffer.from(unsigned), {key,dsaEncoding:'ieee-p1363'}).toString('base64url')
      issued = iat
    }
    const authorization = jwt
    const unique = [...new Set(tokens)]
    const session = dial(endpoint)
    session.on('error', () => {}) // Request streams report errors individually.
    const deadline = setTimeout(() => session.destroy(), 3500)
    try {
      const results = await Promise.allSettled(unique.map(token => new Promise((resolve, reject) => {
        const stream = session.request({':method':'POST', ':path':'/3/device/' + token,
          authorization:'bearer ' + authorization, 'apns-topic':bundle + '.push-type.widgets',
          'apns-push-type':'widgets', 'apns-priority':'5', 'apns-expiration':String(iat + expirationSeconds),
          'apns-collapse-id':'classroom-widget-refresh', 'content-type':'application/json'})
        let status, retryAfter, response = ''
        stream.setEncoding('utf8')
        stream.on('response', headers => { status = Number(headers[':status']); retryAfter = Number(headers['retry-after']) })
        stream.on('data', chunk => { if (response.length < 1024) response += chunk })
        stream.on('error', reject)
        stream.on('close', () => resolve({token,retryAfterMs:60_000}))
        stream.on('end', () => {
          let reason, timestamp
          try { ({reason,timestamp} = JSON.parse(response)) } catch {}
          if (status === 410 && reason === 'Unregistered' && Number.isFinite(timestamp)) {
            resolve({token,unregisteredAt:timestamp})
          } else if (status === 403 && reason === 'ExpiredProviderToken') {
            if (jwt === authorization) jwt = null
            resolve({token,retryAfterMs:60_000})
          } else if ([400,403,410].includes(status)) {
            // A token may work after the provider fixes its environment, topic, or key.
            // Do not replay the rejected combination on every roster observation.
            resolve({token,blockedConfiguration:send.configurationID})
          } else if (status >= 500) resolve({token,retryAfterMs:900_000})
          else if (status === 429) resolve({token,retryAfterMs:Math.max(60,Number.isFinite(retryAfter) ? retryAfter : 0)*1000})
          else if (status === 200) resolve(null)
          else resolve(status ? {token,blockedConfiguration:send.configurationID} : {token,retryAfterMs:60_000})
        })
        stream.end(body)
      })))
      return results.flatMap((result,i) => result.status === 'rejected'
        ? [{token:unique[i],retryAfterMs:60_000}] : result.value ? [result.value] : [])
    } finally { clearTimeout(deadline); session.destroy() }
  }
  const publicKey = createPublicKey(key).export({type:'spki',format:'der'})
  send.configurationID = createHash('sha256').update(publicKey).update(JSON.stringify(
    [team,kid,bundle,environment,env.WIDGET_APNS_CONFIGURATION_REVISION ?? ''])).digest('hex')
  return send
}
