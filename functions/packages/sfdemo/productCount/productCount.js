/**
 * @openapi
 * /productCount:
 *   get:
 *     operationId: productCount
 *     summary: Count Product2 records via Salesforce SOQL
 *     description: Authenticates with JWT Bearer, synthesizes AppLink x-client-context, then queries via @heroku/applink parseRequest → dataApi. JWT subject / user / org come from Named Credential headers.
 *     tags:
 *       - Salesforce
 *     responses:
 *       '200':
 *         description: Product2 count
 *         content:
 *           application/json:
 *             schema:
 *               $ref: '#/components/schemas/ProductCountResponse'
 *       '500':
 *         description: Salesforce auth or query failure
 *         content:
 *           application/json:
 *             schema:
 *               $ref: '#/components/schemas/ErrorResponse'
 */

/**
 * @openapi
 * components:
 *   schemas:
 *     ProductCountResponse:
 *       type: object
 *       required:
 *         - objectName
 *         - count
 *         - source
 *       properties:
 *         objectName:
 *           type: string
 *           example: Product2
 *         count:
 *           type: integer
 *           example: 4
 *         source:
 *           type: string
 *           example: DigitalOcean Functions → @heroku/applink parseRequest → dataApi (JWT + NC identity)
 *     ErrorResponse:
 *       type: object
 *       required:
 *         - error
 *       properties:
 *         error:
 *           type: string
 *           example: JWT token exchange failed
 */

const sf = require('./salesforce')

async function countProducts(event = {}) {
  const { context } = await sf.parseRequest(event)
  const dataApi = context.org.dataApi
  const result = await dataApi.query('SELECT COUNT() FROM Product2')
  return {
    objectName: 'Product2',
    count: result.totalSize,
    source: 'DigitalOcean Functions → @heroku/applink parseRequest → dataApi (JWT + NC identity)',
  }
}

async function main(event = {}) {
  try {
    const body = await countProducts(event)
    return {
      statusCode: 200,
      headers: {
        'Content-Type': 'application/json',
        'Access-Control-Allow-Origin': '*',
      },
      body,
    }
  } catch (err) {
    return {
      statusCode: 500,
      headers: { 'Content-Type': 'application/json', 'Access-Control-Allow-Origin': '*' },
      body: {
        error: err.message || String(err),
      },
    }
  }
}

module.exports.main = main
