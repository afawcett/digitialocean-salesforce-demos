#!/usr/bin/env node
/**
 * Builds sample force-app ExternalServiceRegistration metadata from openapi/openapi.json.
 * Only operations marked x-salesforce-external-service are imported (listDocuments, createSession).
 */
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = join(dirname(fileURLToPath(import.meta.url)), '..')
const sampleRoot = join(root, '../..')
const specPath = join(root, 'openapi/openapi.json')
const outDir = join(sampleRoot, 'force-app/main/default/externalServiceRegistrations')
const outPath = join(outDir, 'DigitalOceanAppPlatformKbChat.externalServiceRegistration-meta.xml')

const fullSpec = JSON.parse(readFileSync(specPath, 'utf8'))

function toExternalServicesSpec(spec) {
  const esSpec = structuredClone(spec)
  esSpec.info = {
    ...esSpec.info,
    description:
      'App Platform service: list documents and create agent sessions. Auth via Named Credential custom header X-Chat-Secret. Streaming chat is browser-direct (not in this schema).',
  }
  esSpec.servers = [{ url: '/' }]
  esSpec.paths = {}
  for (const [pathKey, pathItem] of Object.entries(spec.paths || {})) {
    const kept = {}
    for (const [method, op] of Object.entries(pathItem || {})) {
      if (op && op['x-salesforce-external-service'] === true) {
        const { 'x-salesforce-external-service': _flag, ...rest } = op
        kept[method] = rest
      }
    }
    if (Object.keys(kept).length) esSpec.paths[pathKey] = kept
  }

  const esSchemaNames = new Set()
  const walk = (node) => {
    if (!node || typeof node !== 'object') return
    if (typeof node.$ref === 'string') {
      const m = node.$ref.match(/^#\/components\/schemas\/(.+)$/)
      if (m) esSchemaNames.add(m[1])
    }
    for (const v of Object.values(node)) walk(v)
  }
  walk(esSpec.paths)
  const allSchemas = esSpec.components?.schemas || {}
  esSpec.components = { schemas: {} }
  let growing = true
  while (growing) {
    growing = false
    const before = esSchemaNames.size
    for (const name of [...esSchemaNames]) {
      if (allSchemas[name] && !esSpec.components.schemas[name]) {
        esSpec.components.schemas[name] = allSchemas[name]
        walk(allSchemas[name])
      }
    }
    if (esSchemaNames.size > before) growing = true
  }
  return esSpec
}

const spec = toExternalServicesSpec(fullSpec)
const activeNames = []
for (const pathItem of Object.values(spec.paths || {})) {
  for (const op of Object.values(pathItem || {})) {
    if (op?.operationId) activeNames.push(op.operationId)
  }
}

const schemaJson = JSON.stringify(spec)
const operations = activeNames.map(
  (name) => `    <operations>
        <active>true</active>
        <name>${name}</name>
    </operations>`
)

const xml = `<?xml version="1.0" encoding="UTF-8"?>
<ExternalServiceRegistration xmlns="http://soap.sforce.com/2006/04/metadata">
    <description>DigitalOcean App Platform KB Chat (listDocuments, createSession).</description>
    <label>DigitalOceanAppPlatformKbChat</label>
    <namedCredential>DigitalOcean_AppPlatform_KbChat</namedCredential>
${operations.join('\n')}
    <registrationProviderType>Custom</registrationProviderType>
    <schema>${schemaJson.replace(/&/g, '&amp;').replace(/</g, '&lt;')}</schema>
    <schemaType>OpenApi</schemaType>
    <schemaUploadFileExtension>json</schemaUploadFileExtension>
    <schemaUploadFileName>openapi</schemaUploadFileName>
    <status>Complete</status>
</ExternalServiceRegistration>
`

mkdirSync(outDir, { recursive: true })
writeFileSync(outPath, xml)
console.log(`Wrote ${outPath}`)
console.log(`Operations: ${activeNames.join(', ') || '(none)'}`)
