const { createSign } = require('crypto')

const USERNAME_HEADER = 'x-salesforce-username'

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

function cfg(event, key, fallback) {
  return process.env[key] || event?.[key] || fallback
}

function inboundHeaders(event = {}) {
  return event.__ow_headers || event.headers || {}
}

function headerValue(headers, name) {
  const want = name.toLowerCase()
  for (const [key, value] of Object.entries(headers || {})) {
    if (String(key).toLowerCase() === want && value != null && String(value).trim()) {
      return String(value).trim()
    }
  }
  return null
}

/** Username from Named Credential header X-Salesforce-Username ({!$User.Username}). */
function usernameFromEvent(event = {}) {
  return headerValue(inboundHeaders(event), USERNAME_HEADER)
}

async function getAccessToken(event = {}, username) {
  const clientId = cfg(event, 'SF_CLIENT_ID')
  const privateKeyPem = cfg(event, 'SF_PRIVATE_KEY')
  // login/test host for JWT exchange (not the org My Domain). Instance URL comes back on the token.
  const loginUrl = (cfg(event, 'SF_LOGIN_URL', 'https://test.salesforce.com') || '').replace(/\/$/, '')

  if (!clientId || !privateKeyPem) {
    throw new Error('Missing SF_CLIENT_ID or SF_PRIVATE_KEY env vars')
  }
  if (!username) {
    throw new Error(`Missing inbound ${USERNAME_HEADER} header (Named Credential {!$User.Username})`)
  }

  const audience = cfg(event, 'SF_AUDIENCE', loginUrl)
  const assertion = signJwt({
    issuer: clientId,
    subject: username,
    audience,
    privateKeyPem: String(privateKeyPem).replace(/\\n/g, '\n'),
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

async function query(accessToken, instanceUrl, soql, event = {}) {
  const apiVersion = cfg(event, 'SF_API_VERSION', 'v67.0')
  const version = String(apiVersion).startsWith('v') ? apiVersion : `v${apiVersion}`
  const url = `${instanceUrl}/services/data/${version}/query?q=${encodeURIComponent(soql)}`
  const res = await fetch(url, {
    headers: {
      Authorization: `Bearer ${accessToken}`,
      Accept: 'application/json',
    },
  })
  const json = await res.json()
  if (!res.ok) {
    throw new Error(`SOQL failed: ${JSON.stringify(json)}`)
  }
  return json
}

module.exports = {
  USERNAME_HEADER,
  usernameFromEvent,
  getAccessToken,
  query,
}
