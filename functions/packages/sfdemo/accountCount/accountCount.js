/**
 * @openapi
 * /accountCount:
 *   get:
 *     operationId: accountCount
 *     summary: Count Account records via Salesforce SOQL
 *     description: Authenticates to Salesforce with JWT Bearer (External Client App). JWT subject is taken from the inbound X-Salesforce-Username header (Named Credential {!$User.Username}). Uses fetch REST query (no @heroku/applink).
 *     tags:
 *       - Salesforce
 *     responses:
 *       '200':
 *         description: Account count
 *         content:
 *           application/json:
 *             schema:
 *               $ref: '#/components/schemas/AccountCountResponse'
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
 *     AccountCountResponse:
 *       type: object
 *       required:
 *         - objectName
 *         - count
 *         - source
 *       properties:
 *         objectName:
 *           type: string
 *           example: Account
 *         count:
 *           type: integer
 *           example: 12
 *         source:
 *           type: string
 *           example: DigitalOcean Functions → Salesforce SOQL (JWT Bearer + fetch)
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

async function countAccounts(event = {}) {
  const username = sf.usernameFromEvent(event)
  const token = await sf.getAccessToken(event, username)
  const result = await sf.query(
    token.access_token,
    token.instance_url,
    'SELECT COUNT() FROM Account',
    event
  )
  return {
    objectName: 'Account',
    count: result.totalSize,
    source: 'DigitalOcean Functions → Salesforce SOQL (JWT Bearer + fetch)',
  }
}

async function main(event = {}) {
  try {
    const body = await countAccounts(event)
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
