#!/usr/bin/env node
/**
 * Build OpenAPI from @openapi JSDoc on Express routes → openapi/openapi.json
 */
import { writeFileSync, mkdirSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import swaggerJSDoc from 'swagger-jsdoc'

const root = join(dirname(fileURLToPath(import.meta.url)), '..')

const definition = {
  openapi: '3.0.3',
  info: {
    title: 'DigitalOcean App Platform KB Chat',
    version: '1.0.0',
    description:
      'App Platform KB agent chat for Salesforce Document Q&A. Apex uses listDocuments + createSession (X-Chat-Secret). Streaming chat is browser-direct with browserToken.',
  },
  servers: [{ url: '/' }],
  tags: [
    { name: 'System', description: 'Health and diagnostics' },
    { name: 'Salesforce', description: 'Named Credential / External Services callouts' },
    { name: 'Agent', description: 'Browser SSE agent chat (not External Services)' },
  ],
}

const spec = swaggerJSDoc({
  definition,
  apis: [join(root, 'src/server.js')],
})

const outDir = join(root, 'openapi')
mkdirSync(outDir, { recursive: true })
const outPath = join(outDir, 'openapi.json')
writeFileSync(outPath, `${JSON.stringify(spec, null, 2)}\n`)

const esOps = Object.values(spec.paths || {})
  .flatMap((p) => Object.values(p))
  .filter((op) => op?.['x-salesforce-external-service'] === true)
  .map((op) => op.operationId)

console.log(`Wrote ${outPath}`)
console.log(`External Services ops (flagged): ${esOps.join(', ') || '(none)'}`)
