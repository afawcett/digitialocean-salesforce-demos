#!/usr/bin/env node
/**
 * Bootstrap Local External Client App OAuth + JWT certificate via Metadata API SOAP.
 *
 * Prerequisites:
 *   - JWT keypair at salesforce/jwt/server.crt (+ server.key, gitignored)
 *   - ExternalClientApplication + PermissionSet already deployed
 *
 * Usage:
 *   node scripts/bootstrap-eca-jwt.mjs
 *   # or: npm run bootstrap:eca
 *
 * Writes consumer key + SF_* vars into .env (preserves existing DO_* keys).
 */
import { readFileSync, writeFileSync, existsSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { execSync } from 'node:child_process'

const sampleRoot = join(dirname(fileURLToPath(import.meta.url)), '..')
const functionsRoot = join(sampleRoot, 'functions')
const TARGET_ORG = process.env.SF_TARGET_ORG || 'sf-do-sample'
const APP = 'DigitalOcean_Functions'
const PERMSET = 'DigitalOcean_Functions_Integration'
const API = '67.0'

function esc(s) {
  return String(s)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
}

function loadEnvFile(path) {
  const out = {}
  if (!existsSync(path)) return out
  for (const line of readFileSync(path, 'utf8').split('\n')) {
    const m = line.match(/^([A-Z0-9_]+)=(.*)$/)
    if (m) out[m[1]] = m[2]
  }
  return out
}

function writeEnvMerged(path, updates) {
  const existing = loadEnvFile(path)
  const merged = { ...existing, ...updates }
  const body = Object.entries(merged)
    .map(([k, v]) => `${k}=${v}`)
    .join('\n')
  writeFileSync(path, body + '\n')
}

function orgDisplay() {
  const raw = execSync(`sf org display --target-org ${TARGET_ORG} --json`, {
    cwd: sampleRoot,
    encoding: 'utf8',
    env: { ...process.env, SF_TEMP_SHOW_SECRETS: 'true' },
  })
  const parsed = JSON.parse(raw)
  if (parsed.status !== 0) throw new Error(raw)
  return parsed.result
}

async function soapCall(instanceUrl, sessionId, bodyInner) {
  const url = `${instanceUrl}/services/Soap/m/${API}`
  const envelope = `<?xml version="1.0" encoding="utf-8"?>
<soapenv:Envelope xmlns:soapenv="http://schemas.xmlsoap.org/soap/envelope/" xmlns:met="http://soap.sforce.com/2006/04/metadata">
  <soapenv:Header>
    <met:SessionHeader><met:sessionId>${esc(sessionId)}</met:sessionId></met:SessionHeader>
  </soapenv:Header>
  <soapenv:Body>
${bodyInner}
  </soapenv:Body>
</soapenv:Envelope>`

  const res = await fetch(url, {
    method: 'POST',
    headers: {
      'Content-Type': 'text/xml; charset=UTF-8',
      SOAPAction: '""',
    },
    body: envelope,
  })
  const text = await res.text()
  if (!res.ok) {
    throw new Error(`Metadata SOAP HTTP ${res.status}: ${text.slice(0, 800)}`)
  }
  if (text.includes('<faultstring>')) {
    const fault = text.match(/<faultstring>([^<]+)/)?.[1] || text.slice(0, 500)
    throw new Error(`Metadata SOAP fault: ${fault}`)
  }
  return text
}

function upsertXml(type, fieldsXml) {
  return `    <met:upsertMetadata>
      <met:metadata xsi:type="met:${type}" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
${fieldsXml}
      </met:metadata>
    </met:upsertMetadata>`
}

function checkCrudSuccess(xml, label) {
  const success = xml.includes('<success>true</success>')
  const errors = [...xml.matchAll(/<message>([^<]+)/g)].map((m) => m[1])
  if (!success) {
    throw new Error(`${label} failed: ${errors.join('; ') || xml.slice(0, 600)}`)
  }
  console.log(`OK  ${label}`)
}

async function readMetadata(instanceUrl, sessionId, type, fullName) {
  const body = `    <met:readMetadata>
      <met:type>${esc(type)}</met:type>
      <met:fullNames>${esc(fullName)}</met:fullNames>
    </met:readMetadata>`
  return soapCall(instanceUrl, sessionId, body)
}

async function queryRest(instanceUrl, sessionId, soql) {
  const url = `${instanceUrl}/services/data/v${API}/query?q=${encodeURIComponent(soql)}`
  const res = await fetch(url, {
    headers: { Authorization: `Bearer ${sessionId}`, Accept: 'application/json' },
  })
  const json = await res.json()
  if (!res.ok) throw new Error(`SOQL failed: ${JSON.stringify(json)}`)
  return json
}

async function assignPermSet(instanceUrl, sessionId, username, permSetName) {
  const users = await queryRest(
    instanceUrl,
    sessionId,
    `SELECT Id FROM User WHERE Username = '${username.replace(/'/g, "\\'")}' LIMIT 1`
  )
  const sets = await queryRest(
    instanceUrl,
    sessionId,
    `SELECT Id FROM PermissionSet WHERE Name = '${permSetName}' LIMIT 1`
  )
  const userId = users.records?.[0]?.Id
  const permSetId = sets.records?.[0]?.Id
  if (!userId || !permSetId) {
    throw new Error(`Could not resolve user/permset for assignment (${username} / ${permSetName})`)
  }

  const existing = await queryRest(
    instanceUrl,
    sessionId,
    `SELECT Id FROM PermissionSetAssignment WHERE AssigneeId = '${userId}' AND PermissionSetId = '${permSetId}' LIMIT 1`
  )
  if (existing.totalSize > 0) {
    console.log('OK  Permission set already assigned')
    return permSetId
  }

  const res = await fetch(`${instanceUrl}/services/data/v${API}/sobjects/PermissionSetAssignment`, {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${sessionId}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({ AssigneeId: userId, PermissionSetId: permSetId }),
  })
  const json = await res.json()
  if (!res.ok) throw new Error(`Permset assign failed: ${JSON.stringify(json)}`)
  console.log('OK  Assigned permission set to JWT subject user')
  return permSetId
}

async function main() {
  const certPath = join(functionsRoot, 'salesforce/jwt/server.crt')
  const keyPath = join(functionsRoot, 'salesforce/jwt/server.key')
  if (!existsSync(certPath) || !existsSync(keyPath)) {
    throw new Error(`Missing JWT keypair. Expected ${certPath} and ${keyPath}`)
  }

  const pem = readFileSync(certPath, 'utf8').trim()
  // Metadata expects PEM content; keep headers.
  const org = orgDisplay()
  const { instanceUrl, accessToken, username, id: orgId } = org
  if (!accessToken) {
    throw new Error('No access token from sf org display — set SF_TEMP_SHOW_SECRETS=true')
  }

  console.log(`Org:      ${username}`)
  console.log(`Instance: ${instanceUrl}`)
  console.log(`App:      ${APP}`)

  // 1) Configurable policies (enable OAuth plugin)
  {
    const xml = await soapCall(
      instanceUrl,
      accessToken,
      upsertXml(
        'ExtlClntAppConfigurablePolicies',
        `        <met:fullName>${APP}_plcy</met:fullName>
        <met:externalClientApplication>${APP}</met:externalClientApplication>
        <met:isEnabled>true</met:isEnabled>
        <met:isOauthPluginEnabled>true</met:isOauthPluginEnabled>
        <met:label>${APP}_plcy</met:label>`
      )
    )
    checkCrudSuccess(xml, 'ExtlClntAppConfigurablePolicies')
  }

  // 2) OAuth settings (scopes). oauthLink is system-managed after first save.
  {
    const xml = await soapCall(
      instanceUrl,
      accessToken,
      upsertXml(
        'ExtlClntAppOauthSettings',
        `        <met:fullName>${APP}_oauth</met:fullName>
        <met:commaSeparatedOauthScopes>Api, RefreshToken, Web, OpenID</met:commaSeparatedOauthScopes>
        <met:externalClientApplication>${APP}</met:externalClientApplication>
        <met:isFirstPartyAppEnabled>false</met:isFirstPartyAppEnabled>
        <met:label>${APP}_oauth</met:label>`
      )
    )
    checkCrudSuccess(xml, 'ExtlClntAppOauthSettings')
  }

  // 3) Global OAuth settings — certificate enables JWT Bearer
  {
    const callback = `${instanceUrl}/services/oauth2/callback`
    const xml = await soapCall(
      instanceUrl,
      accessToken,
      upsertXml(
        'ExtlClntAppGlobalOauthSettings',
        `        <met:fullName>${APP}_glbloauth</met:fullName>
        <met:callbackUrl>${esc(callback)}</met:callbackUrl>
        <met:certificate>${esc(pem)}</met:certificate>
        <met:externalClientApplication>${APP}</met:externalClientApplication>
        <met:isClientCredentialsFlowEnabled>false</met:isClientCredentialsFlowEnabled>
        <met:isCodeCredFlowEnabled>false</met:isCodeCredFlowEnabled>
        <met:isDeviceFlowEnabled>false</met:isDeviceFlowEnabled>
        <met:isNamedUserJwtEnabled>false</met:isNamedUserJwtEnabled>
        <met:isPkceRequired>true</met:isPkceRequired>
        <met:isSecretRequiredForRefreshToken>true</met:isSecretRequiredForRefreshToken>
        <met:label>${APP}_glbloauth</met:label>
        <met:shouldRotateConsumerKey>false</met:shouldRotateConsumerKey>
        <met:shouldRotateConsumerSecret>false</met:shouldRotateConsumerSecret>`
      )
    )
    checkCrudSuccess(xml, 'ExtlClntAppGlobalOauthSettings (JWT cert)')
  }

  // 4) Confirm permission set exists (policies want developer Name, not Id)
  const permSets = await queryRest(
    instanceUrl,
    accessToken,
    `SELECT Id, Name FROM PermissionSet WHERE Name = '${PERMSET}' LIMIT 1`
  )
  if (!permSets.records?.[0]?.Id) {
    throw new Error(`Permission set ${PERMSET} not found — deploy it first`)
  }

  // 5) OAuth policies — AdminApprovedPreAuthorized + permission set name(s)
  {
    const xml = await soapCall(
      instanceUrl,
      accessToken,
      upsertXml(
        'ExtlClntAppOauthConfigurablePolicies',
        `        <met:fullName>${APP}_oauthPlcy</met:fullName>
        <met:externalClientApplication>${APP}</met:externalClientApplication>
        <met:commaSeparatedPermissionSet>${PERMSET}</met:commaSeparatedPermissionSet>
        <met:ipRelaxationPolicyType>Bypass</met:ipRelaxationPolicyType>
        <met:isClientCredentialsFlowEnabled>false</met:isClientCredentialsFlowEnabled>
        <met:label>${APP}_oauthPlcy</met:label>
        <met:permittedUsersPolicyType>AdminApprovedPreAuthorized</met:permittedUsersPolicyType>
        <met:refreshTokenPolicyType>Infinite</met:refreshTokenPolicyType>
        <met:requiredSessionLevel>STANDARD</met:requiredSessionLevel>`
      )
    )
    checkCrudSuccess(xml, 'ExtlClntAppOauthConfigurablePolicies')
  }

  // 6) Assign permset to JWT subject (running user)
  await assignPermSet(instanceUrl, accessToken, username, PERMSET)

  // 7) Read consumer key
  const glbl = await readMetadata(instanceUrl, accessToken, 'ExtlClntAppGlobalOauthSettings', `${APP}_glbloauth`)
  const consumerKey = glbl.match(/<consumerKey>([^<]+)/)?.[1]
  if (!consumerKey) {
    throw new Error(`Could not read consumerKey from Global OAuth settings:\n${glbl.slice(0, 800)}`)
  }
  console.log(`OK  Consumer key: ${consumerKey.slice(0, 12)}…`)

  // Scratch/sandbox JWT audience
  const loginUrl = 'https://test.salesforce.com'
  const privateKeyEscaped = readFileSync(keyPath, 'utf8').replace(/\n/g, '\\n')

  // JWT subject is supplied at callout time via Named Credential header X-Salesforce-Username.
  // SF_LOGIN_URL is login/test host for token exchange; API instance_url comes from the token response.
  writeEnvMerged(join(sampleRoot, '.env'), {
    SF_CLIENT_ID: consumerKey,
    SF_LOGIN_URL: loginUrl,
    SF_AUDIENCE: loginUrl,
    SF_PRIVATE_KEY: privateKeyEscaped,
    SF_ORG_ID: orgId,
    SF_API_VERSION: `v${API}`,
  })
  console.log(`Wrote SF_* credentials into ${join(sampleRoot, '.env')}`)

  // Smoke-test JWT locally before deploying the Function
  const { createSign } = await import('node:crypto')
  function b64url(input) {
    return Buffer.from(input).toString('base64').replace(/=/g, '').replace(/\+/g, '-').replace(/\//g, '_')
  }
  const now = Math.floor(Date.now() / 1000)
  const header = b64url(JSON.stringify({ alg: 'RS256', typ: 'JWT' }))
  const payload = b64url(
    JSON.stringify({
      iss: consumerKey,
      sub: username,
      aud: loginUrl,
      exp: now + 300,
      iat: now,
    })
  )
  const data = `${header}.${payload}`
  const signer = createSign('RSA-SHA256')
  signer.update(data)
  signer.end()
  const assertion = `${data}.${signer
    .sign(readFileSync(keyPath, 'utf8'))
    .toString('base64')
    .replace(/=/g, '')
    .replace(/\+/g, '-')
    .replace(/\//g, '_')}`

  const tokenRes = await fetch(`${loginUrl}/services/oauth2/token`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      assertion,
    }),
  })
  const tokenJson = await tokenRes.json()
  if (!tokenRes.ok) {
    console.error('JWT smoke test FAILED (may need 2–10 min for OAuth propagation):')
    console.error(JSON.stringify(tokenJson, null, 2))
    process.exitCode = 2
    return
  }
  console.log('OK  JWT Bearer token exchange succeeded')

  const soqlRes = await fetch(
    `${tokenJson.instance_url}/services/data/v${API}/query?q=${encodeURIComponent('SELECT COUNT() FROM Product2')}`,
    { headers: { Authorization: `Bearer ${tokenJson.access_token}` } }
  )
  const soqlJson = await soqlRes.json()
  if (!soqlRes.ok) {
    throw new Error(`Product2 COUNT SOQL failed: ${JSON.stringify(soqlJson)}`)
  }
  console.log(`OK  Product2 count = ${soqlJson.totalSize}`)
}

main().catch((err) => {
  console.error(err.message || err)
  process.exit(1)
})
