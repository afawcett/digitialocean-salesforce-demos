#!/usr/bin/env node
/**
 * Builds force-app ExternalServiceRegistration metadata from the
 * Salesforce-oriented OpenAPI document under functions/salesforce/.
 */
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const sampleRoot = join(dirname(fileURLToPath(import.meta.url)), '..')
const functionsRoot = join(sampleRoot, 'functions')
const specPath = join(functionsRoot, 'salesforce/openapi.external-services.json')
const outDir = join(sampleRoot, 'force-app/main/default/externalServiceRegistrations')
const outPath = join(outDir, 'DigitalOceanFunctions.externalServiceRegistration-meta.xml')

const spec = JSON.parse(readFileSync(specPath, 'utf8'))
const schemaJson = JSON.stringify(spec)

const operations = []
for (const pathItem of Object.values(spec.paths || {})) {
  for (const method of Object.keys(pathItem)) {
    const op = pathItem[method]
    if (op?.operationId) {
      operations.push(`    <operations>
        <active>true</active>
        <name>${op.operationId}</name>
    </operations>`)
    }
  }
}

const xml = `<?xml version="1.0" encoding="UTF-8"?>
<ExternalServiceRegistration xmlns="http://soap.sforce.com/2006/04/metadata">
    <description>DigitalOcean Functions sample API (hello + productCount + accountCount).</description>
    <label>DigitalOceanFunctions</label>
    <namedCredential>DigitalOcean_Functions</namedCredential>
${operations.join('\n')}
    <registrationProviderType>Custom</registrationProviderType>
    <schema>${schemaJson.replace(/&/g, '&amp;').replace(/</g, '&lt;')}</schema>
    <schemaType>OpenApi</schemaType>
    <schemaUploadFileExtension>json</schemaUploadFileExtension>
    <schemaUploadFileName>openapi.external-services</schemaUploadFileName>
    <status>Complete</status>
</ExternalServiceRegistration>
`

mkdirSync(outDir, { recursive: true })
writeFileSync(outPath, xml)
console.log(`Wrote ${outPath}`)
console.log(`Operations: ${operations.map((o) => o.match(/<name>([^<]+)/)[1]).join(', ')}`)
