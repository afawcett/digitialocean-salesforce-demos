# Exploring DigitalOcean as a Managed AI Path for Salesforce

> Choice fuels innovation—but it can also tip into analysis paralysis. On Salesforce, the native and often default AI path is Einstein and assocaited tools such as Prompt Builder and Agent Builder. That works well for many teams, yet cost, usage patterns, the weight of an Einstein dependency or broader strategic preferences can push app developers elsewhere—especially when you want close access and control over the models, data, and processing yourself. So: **as a Salesforce developer, can you choose an alternative AI stack without going bare-metal and managing your own AI infrastructure?**
>
> — Excerpt from the blog post [*Exploring DigitalOcean as a Managed AI Path for Salesforce*](https://andyinthecloud.com/2026/08/11/exploring-digitalocean-as-a-managed-ai-path-for-salesforce/)

## Table of Contents

- [Introduction](#introduction)
- [Prerequisites](#prerequisites)
- [1. Scratch Org](#1-scratch-org)
- [2. Demo Data](#2-demo-data)
- [3. Credentials](#3-credentials)
- [4. Functions](#4-functions)
  - [4.1 Deploy](#41-deploy)
  - [4.2 Connect](#42-connect)
  - [4.3 Smoke Test](#43-smoke-test)
- [5. Knowledge Bases](#5-knowledge-bases)
  - [5.1 UI](#51-ui)
  - [5.2 CLI](#52-cli)
- [6. Batch Inference](#6-batch-inference)
- [7. App Platform](#7-app-platform)
  - [7.1 Configure](#71-configure)
  - [7.2 Deploy](#72-deploy)
  - [7.3 Connect](#73-connect)
  - [7.4 Try it](#74-try-it)
- [Layout](#layout)
- [Clean Up](#clean-up)

## Introduction

End-to-end sample for four DigitalOcean capabilities called from Salesforce:

1. **Functions** — Secure web Functions + OpenAPI → External Services (with JWT call-back into the org)
2. **Knowledge Bases + Serverless Inference** — upload a PDF, index it, ask questions from an LWC
3. **Batch Inference** — overnight digest of `Customer_Feedback__c` → Product2 summary fields + Tasks
4. **App Platform** — hosted document agents you chat with from Salesforce

This folder is self-contained. Run every command from this directory.

| Capability | Architecture |
|---|---|
| **Functions**<br/>Secure web Functions + OpenAPI → External Services (with JWT call-back into the org) | <img src="images/faas.svg" alt="Functions architecture" width="100%" /> |
| **Knowledge Bases**<br/>Upload a PDF, index it, ask questions from an LWC (Knowledge Bases + Serverless Inference) | <img src="images/kbrag.svg" alt="Knowledge Base RAG architecture" width="100%" /> |
| **Batch Inference**<br/>Overnight digest of `Customer_Feedback__c` → Product2 summary fields + Tasks | <img src="images/batch-inference.svg" alt="Batch Inference architecture" width="100%" /> |
| **App Platform**<br/>Hosted document agents you chat with from Salesforce | <img src="images/appplatform-kbchat.svg" alt="App Platform document agents architecture" width="100%" /> |

Screenshots from the blog walkthrough for each use case:

| Capability | What you build | Screenshots |
|---|---|---|
| **Functions** | Secure web Functions invoked from Apex via External Services (`hello`, `accountCount`, `productCount`) | <img src="images/hellofunc.png" alt="DigitalOcean Functions hello" width="520" /> <img src="images/externalservicesfunctions.png" alt="External Service in Salesforce Setup" width="520" /> |
| **Knowledge Bases** | Upload a PDF in Salesforce, index it on DigitalOcean, ask grounded questions | <img src="images/adddoc.png" alt="Add a document" width="520" /> <img src="images/askdoc.png" alt="Ask Documents Q&A" width="520" /> <img src="images/dokbdash.png" alt="DigitalOcean Knowledge Base dashboard" width="520" /> |
| **Batch Inference** | Overnight feedback digest written back to Product2 summaries and Tasks | <img src="images/productfeedback.png" alt="Customer feedback related list" width="520" /> <img src="images/productdetails.png" alt="Product batch summary fields" width="520" /> <img src="images/batchinf.png" alt="DigitalOcean Batch Inference job queue" width="520" /> |
| **App Platform** | Chat with a hosted agent over the same indexed documents | <img src="images/askappplatform.png" alt="Ask via App Platform" width="520" /> |

## Prerequisites

| Tool | Notes |
|------|--------|
| [Salesforce CLI](https://developer.salesforce.com/tools/salesforcecli) (`sf`) | Authenticated Dev Hub (`sf org list` shows a Dev Hub) |
| [doctl](https://docs.digitalocean.com/reference/doctl/) | `doctl auth init` + `doctl serverless install` |
| Node.js 18+ | OpenAPI / ECA bootstrap helpers |
| Docker | App Platform image build/push (§7) |
| `openssl`, `jq`, `curl` | Secrets + Connect API helpers |

DigitalOcean account needs access to **Functions**, **Inference / Batch Inference**, **Knowledge Bases** (Gradient AI), **App Platform**, and a **Container Registry**.

Default scratch org alias used below: **`sf-do-sample`**.

## 1. Scratch Org

```bash
sf org create scratch \
  --definition-file config/project-scratch-def.json \
  --alias sf-do-sample \
  --set-default \
  --duration-days 7

# Needed at deploy for DigitalOcean_Config.Default (sfdx-project.json replacements)
export DIGITALOCEAN_PROJECT_ID="$(doctl projects list --format ID --no-header | head -1)"

sf project deploy start --source-dir force-app --target-org sf-do-sample --wait 30
```

## 2. Demo Data

Load sample Product2 records and `Customer_Feedback__c` for the Batch Inference demo.

```bash
./bin/data.sh
```

## 3. Credentials

Uses your DigitalOcean personal access token (`DIGITALOCEAN_TOKEN`, or the token from `doctl` auth) for both Platform and Inference Named Credentials:

```bash
# optional if doctl is already authenticated
export DIGITALOCEAN_TOKEN=dop_v1_...
./bin/configure-do-credentials.sh
```

## 4. Functions

### 4.1 Deploy

Create a namespace, set local secrets, then deploy.

```bash
# Create Functions namespace
doctl serverless namespaces create --label sfdemo --region nyc1

# Create access key and connect local doctl to sfdemo
NS_ID="$(doctl serverless namespaces list -o json | jq -r '.[] | select(.label=="sfdemo") | .namespace')"
ACCESS_KEY="$(doctl serverless key create --name laptop --namespace "$NS_ID" --expiration 30d -o json | jq -Rs -r 'match("\\[[\\s\\S]*\\]";"m").string | fromjson | .[0] | "\(.id):\(.secret)"')"
doctl serverless connect sfdemo --access-key "$ACCESS_KEY"
doctl serverless status

# Local secrets
cp env.example .env

# Set DIGITALOCEAN_FUNCTIONS_WEB_SECRET in .env (e.g. openssl rand -hex 32)
openssl req -x509 -nodes -newkey rsa:2048 -keyout functions/salesforce/jwt/server.key -out functions/salesforce/jwt/server.crt -days 3650 -subj "/CN=DigitalOcean Functions JWT"

# Register JWT auth in Salesforce and write deploy env vars
./bin/functions-apex.sh init

# Deploy Functions (reads secrets from .env)
doctl serverless deploy functions --env .env
```

### 4.2 Connect

Point the org at the deployed Functions so Apex can call them.

```bash
./bin/functions-apex.sh connect
```

### 4.3 Smoke Test

Call Functions from curl and from Apex.

```bash
npm run invoke
./bin/functions-apex.sh hello
./bin/functions-apex.sh accounts
./bin/functions-apex.sh products
```

## 5. Knowledge Bases

Bring **your own PDF** (product manual, API guide, etc.). There is no sample PDF in this repo.

### 5.1 UI

Open the Ask Documents tab, upload a PDF, wait for indexing, then ask questions.

```bash
sf org open --target-org sf-do-sample --path /lightning/n/Do_KB_File_Chat
```

### 5.2 CLI

Same flow via Apex (upload a Salesforce File, create/index a KB, ask a question). `kb-apex.sh` wraps `sf` / anonymous Apex — DigitalOcean is called from the org, not `doctl`.

```bash
./bin/kb-apex.sh upload /path/to/your.pdf
./bin/kb-apex.sh ingest
# Re-run until indexed (reads .kb.json from ingest)
./bin/kb-apex.sh poll
QUESTION='What is this document about?' ./bin/kb-apex.sh query
```

## 6. Batch Inference

No extra DigitalOcean setup — uses the Inference credentials from §3. Discover account-specific Spaces hosts, deploy Remote Site Settings, then submit/poll/apply via Apex (`batch-apex.sh`, not `doctl`):

```bash
# Probe Inference API for Spaces hosts; deploy Remote Site Settings
./bin/batch-apex.sh spaces

# Submit batch job from Customer_Feedback__c
./bin/batch-apex.sh submit
# Re-run until status is completed
./bin/batch-apex.sh poll
./bin/batch-apex.sh apply
```

Open the **Batch Feedback** app (or a Product record) to review summaries and Tasks.

## 7. App Platform

Host document agents on **App Platform** that Salesforce can chat with over your indexed documents. Upload / indexing stays on Ask Documents (§5) — this path reads the same Knowledge Bases tagged `sf-file-chat`.

Requires §4.1 (`functions-apex.sh init`) so the agent can reuse the Functions JWT for org data tools, and at least one ready Knowledge Base from §5.

### 7.1 Configure

Inference and Platform API access reuse the same DigitalOcean token from §3 (`DIGITALOCEAN_TOKEN` / `doctl` auth). Add the chat shared secret to the `.env` from §4:

```bash
# Shared secret for X-Chat-Secret (Salesforce EC Token ↔ App Platform)
echo "CHAT_SHARED_SECRET=$(openssl rand -hex 32)" >> .env
```

### 7.2 Deploy

This step publishes the Node agent as an App Platform service and wires in the secrets it needs at runtime. The helper is worth using here: the awkward part isn’t `docker build`, it’s create-vs-update on the app plus merging JWT / chat / inference secrets into the App Platform spec via the API.

Concretely, `./bin/appplatform-apex.sh deploy` will:

1. Resolve your Container Registry name (`DOCR_REGISTRY` in `.env`, or `doctl registry get` — errors if neither is available)
2. Log in to DOCR, build the image from `applications/appplatform-kbchat`, and push `:latest`
3. Create the App Platform app from `.do/app.yaml` (or update it if `APP_NAME` already exists)
4. Inject runtime secrets and config (chat shared secret, DigitalOcean token from §3, Salesforce JWT from §4.1, model / tag)
5. Write `PUBLIC_BASE_URL` back into `.env` once a live URL is known

```bash
./bin/appplatform-apex.sh deploy
# Wait until the app has a live URL (doctl apps get <id>), then connect.
```

Optional: `APP_NAME` (default `sf-kb-app-chat`).

### 7.3 Connect

Sync Named Credential + CSP Trusted Site URLs, generate the External Service, deploy additive Salesforce metadata, and upsert the ChatSecret:

```bash
./bin/appplatform-apex.sh connect
```

### 7.4 Try it

```bash
./bin/appplatform-apex.sh open
# or: sf org open --target-org sf-do-sample --path /lightning/n/Do_KB_App_Chat
```

Pick a ready document and ask a question — the response streams back into Salesforce from App Platform.

## Layout

```text
.
├── force-app/          Salesforce metadata (Apex, LWC, NC/ES, objects, apps)
├── functions/          DigitalOcean Functions package (doctl deploy .)
├── applications/       App Platform services (document agents)
├── data/               Product2 + Customer_Feedback__c seed
├── images/             Screenshots (Functions, KB, Batch, App Platform)
├── scripts/            OpenAPI/ECA helpers + anonymous Apex
├── bin/                Happy-path wrappers (data, credentials, functions, kb, batch, appplatform)
├── config/             Scratch org definition
├── env.example         Secrets template → copy to .env
└── README.md           This file
```

## Clean Up

- Scratch: `sf org delete scratch --target-org sf-do-sample --no-prompt`
- Functions namespace: `doctl serverless namespaces list` then delete the `sfdemo` namespace
- App Platform: `doctl apps list` then delete `sf-kb-app-chat` (or your `APP_NAME`)
- Knowledge Bases: delete KBs named/tagged `sf-do-sample` / `sf-do-sample-kb` in the DigitalOcean Control Panel (or Gradient API)
- Re-seed data only: `CLEAN=1 ./bin/data.sh`
