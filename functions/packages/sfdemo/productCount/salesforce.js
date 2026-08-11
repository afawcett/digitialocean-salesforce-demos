const { createSign, randomUUID } = require('crypto')
const { parseRequest: parseApplinkRequest } = require('@heroku/applink')

const USERNAME_HEADER = 'x-salesforce-username'
const USER_ID_HEADER = 'x-salesforce-user-id'
const ORG_ID_HEADER = 'x-salesforce-org-id'
const REQUEST_ID_HEADER = 'x-request-id'
const CLIENT_CONTEXT_HEADER = 'x-client-context'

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

function apiVersionFromEvent(event = {}) {
  const configured = cfg(event, 'SF_API_VERSION', '')
  if (configured) return String(configured).replace(/^v/i, '')

  const ua = headerValue(inboundHeaders(event), 'user-agent') || ''
  const m = ua.match(/SFDC-Callout\/(\d+(?:\.\d+)?)/i)
  if (m) return m[1].includes('.') ? m[1] : `${m[1]}.0`
  return '67.0'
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

/**
 * Build documented AppLink x-client-context (base64 JSON), then call AppLink parseRequest.
 * Identity from NC headers; accessToken + orgDomainUrl from JWT token response.
 */
async function parseRequest(event = {}) {
  const headers = inboundHeaders(event)
  const username = usernameFromEvent(event)
  const userId = headerValue(headers, USER_ID_HEADER)
  const orgId = headerValue(headers, ORG_ID_HEADER)
  if (!userId) {
    throw new Error(`Missing inbound ${USER_ID_HEADER} header (Named Credential {!$User.Id})`)
  }
  if (!orgId) {
    throw new Error(`Missing inbound ${ORG_ID_HEADER} header (Named Credential {!$Organization.Id})`)
  }

  const token = await getAccessToken(event, username)
  if (!token.access_token || !token.instance_url) {
    throw new Error('JWT token response missing access_token or instance_url')
  }

  const clientContext = {
    accessToken: token.access_token,
    apiVersion: apiVersionFromEvent(event),
    requestId: headerValue(headers, REQUEST_ID_HEADER) || randomUUID(),
    orgId,
    orgDomainUrl: token.instance_url,
    namespace: null,
    userContext: {
      userId,
      username,
    },
  }

  const encoded = Buffer.from(JSON.stringify(clientContext), 'utf8').toString('base64')
  const parsed = parseApplinkRequest(
    { [CLIENT_CONTEXT_HEADER]: encoded },
    event.__ow_body || event.body || {},
    console
  )

  return {
    ...parsed,
    token,
    clientContext,
  }
}

module.exports = {
  USERNAME_HEADER,
  USER_ID_HEADER,
  ORG_ID_HEADER,
  usernameFromEvent,
  getAccessToken,
  parseRequest,
}
