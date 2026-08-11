/**
 * @openapi
 * /hello:
 *   get:
 *     operationId: hello
 *     summary: Hello from DigitalOcean
 *     description: Returns a greeting from a DigitalOcean Function. Optional name query parameter personalizes the message.
 *     tags:
 *       - Hello
 *     parameters:
 *       - name: name
 *         in: query
 *         required: false
 *         description: Name to greet
 *         schema:
 *           type: string
 *           example: Salesforce
 *     responses:
 *       '200':
 *         description: Greeting response
 *         content:
 *           application/json:
 *             schema:
 *               $ref: '#/components/schemas/HelloResponse'
 *   post:
 *     operationId: helloPost
 *     summary: Hello from DigitalOcean (POST)
 *     description: Same greeting as GET, accepting name in a JSON body.
 *     tags:
 *       - Hello
 *     requestBody:
 *       required: false
 *       content:
 *         application/json:
 *           schema:
 *             $ref: '#/components/schemas/HelloRequest'
 *     responses:
 *       '200':
 *         description: Greeting response
 *         content:
 *           application/json:
 *             schema:
 *               $ref: '#/components/schemas/HelloResponse'
 */

/**
 * @openapi
 * components:
 *   schemas:
 *     HelloRequest:
 *       type: object
 *       properties:
 *         name:
 *           type: string
 *           example: Salesforce
 *           description: Name to greet
 *     HelloResponse:
 *       type: object
 *       required:
 *         - message
 *         - name
 *         - source
 *       properties:
 *         message:
 *           type: string
 *           example: Hello from DigitalOcean, Salesforce!
 *         name:
 *           type: string
 *           example: Salesforce
 *         source:
 *           type: string
 *           example: DigitalOcean Functions
 */

function greet(name) {
  const who = (name && String(name).trim()) || 'world'
  return {
    message: `Hello from DigitalOcean, ${who}!`,
    name: who,
    source: 'DigitalOcean Functions',
  }
}

function main(event = {}) {
  const body = greet(event.name)

  return {
    statusCode: 200,
    headers: {
      'Content-Type': 'application/json',
      'Access-Control-Allow-Origin': '*',
      'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
      'Access-Control-Allow-Headers': 'Content-Type',
    },
    body,
  }
}

module.exports.main = main
