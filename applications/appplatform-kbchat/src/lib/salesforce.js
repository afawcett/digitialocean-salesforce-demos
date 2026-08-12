/**
 * JWT Bearer → Salesforce REST SOQL (same pattern as Functions accountCount).
 */
import { createSign, randomBytes, createHmac } from 'node:crypto'

function b64url(input) {
  return Buffer.from(input)
    .toString('base64')
    .replace(/=/g, '')
    .replace(/\+/g, '-')
    .replace(/\//g, '_')
}

function signJwt({ issuer, subject, audience, privateKeyPem, expiresInSec = 300 }) {
  const now = Math.floor(Date.now() / 1000)
  const header = { alg: 'RS256', typ: 'JWT' }
  const payload = {
    iss: issuer,
    sub: subject,
    aud: audience,
    exp: now + expiresInSec,
    iat: now,
  }
  const data = `${b64url(JSON.stringify(header))}.${b64url(JSON.stringify(payload))}`
  const signer = createSign('RSA-SHA256')
  signer.update(data)
  signer.end()
  const sig = signer
    .sign(privateKeyPem)
    .toString('base64')
    .replace(/=/g, '')
    .replace(/\+/g, '-')
    .replace(/\//g, '_')
  return `${data}.${sig}`
}

function requireEnv(name) {
  const v = process.env[name]
  if (!v) throw new Error(`${name} is required`)
  return v
}

export async function getSalesforceAccessToken(username) {
  const clientId = requireEnv('SF_CLIENT_ID')
  const privateKeyPem = String(requireEnv('SF_PRIVATE_KEY')).replace(/\\n/g, '\n')
  const loginUrl = (process.env.SF_LOGIN_URL || 'https://test.salesforce.com').replace(/\/$/, '')
  const audience = process.env.SF_AUDIENCE || loginUrl
  const subject = username
  if (!subject) throw new Error('Salesforce username (JWT subject) is required')

  const assertion = signJwt({
    issuer: clientId,
    subject,
    audience,
    privateKeyPem,
  })
  const body = new URLSearchParams({
    grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
    assertion,
  })
  const tokenRes = await fetch(`${loginUrl}/services/oauth2/token`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body,
  })
  const tokenJson = await tokenRes.json()
  if (!tokenRes.ok) {
    throw new Error(`JWT token exchange failed: ${JSON.stringify(tokenJson)}`)
  }
  return tokenJson
}

/** Read-only SOQL guardrails for the agent tool. */
export function assertSafeSoql(soql) {
  const q = String(soql || '').trim()
  if (!q) throw new Error('soql is required')
  if (q.length > 4000) throw new Error('soql too long')
  if (q.includes(';')) throw new Error('multiple statements are not allowed')
  const head = q.replace(/^\s*\(/, '').trimStart()
  if (!/^select\b/i.test(head)) {
    throw new Error('only SELECT queries are allowed')
  }
  if (/\b(insert|update|delete|upsert|merge|undelete|convertlead)\b/i.test(q)) {
    throw new Error('DML keywords are not allowed')
  }
  return q
}

export async function runSoql(soql, username) {
  const safe = assertSafeSoql(soql)
  const { access_token, instance_url } = await getSalesforceAccessToken(username)
  const apiVersion = process.env.SF_API_VERSION || 'v67.0'
  const version = String(apiVersion).startsWith('v') ? apiVersion : `v${apiVersion}`
  const url = `${instance_url}/services/data/${version}/query?q=${encodeURIComponent(safe)}`
  const res = await fetch(url, {
    headers: {
      Authorization: `Bearer ${access_token}`,
      Accept: 'application/json',
    },
  })
  const json = await res.json()
  if (!res.ok) {
    throw new Error(`SOQL failed: ${JSON.stringify(json)}`)
  }
  // Cap payload size for the model context.
  const records = Array.isArray(json.records) ? json.records.slice(0, 25) : []
  return {
    totalSize: json.totalSize,
    done: json.done,
    records,
  }
}

export function mintBrowserToken(sessionId) {
  const secret = requireEnv('CHAT_SHARED_SECRET')
  const nonce = randomBytes(16).toString('hex')
  const exp = Math.floor(Date.now() / 1000) + 60 * 60 // 1 hour
  const payload = `${sessionId}.${exp}.${nonce}`
  const sig = createHmac('sha256', secret).update(payload).digest('hex')
  return Buffer.from(`${payload}.${sig}`).toString('base64url')
}

export function verifyBrowserToken(token, sessionId) {
  try {
    const secret = requireEnv('CHAT_SHARED_SECRET')
    const raw = Buffer.from(String(token || ''), 'base64url').toString('utf8')
    const parts = raw.split('.')
    if (parts.length !== 4) return false
    const [sid, expStr, nonce, sig] = parts
    if (sid !== sessionId) return false
    const exp = Number(expStr)
    if (!Number.isFinite(exp) || exp < Math.floor(Date.now() / 1000)) return false
    const payload = `${sid}.${expStr}.${nonce}`
    const expected = createHmac('sha256', secret).update(payload).digest('hex')
    return expected === sig
  } catch {
    return false
  }
}
