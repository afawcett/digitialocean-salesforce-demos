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
- [Layout](#layout)
- [Clean Up](#clean-up)

## Introduction

End-to-end sample for three DigitalOcean capabilities called from Salesforce:

1. **Functions** — Secure web Functions + OpenAPI → External Services (with JWT call-back into the org)
2. **Knowledge Bases + Serverless Inference** — upload a PDF, index it, ask questions from an LWC
3. **Batch Inference** — overnight digest of `Customer_Feedback__c` → Product2 summary fields + Tasks

This folder is self-contained. Run every command from this directory.

| Functions | Knowledge Bases | Batch Inference |
|---|---|---|
| Secure web Functions + OpenAPI → External Services (with JWT call-back into the org) | Upload a PDF, index it, ask questions from an LWC (Knowledge Bases + Serverless Inference) | Overnight digest of `Customer_Feedback__c` → Product2 summary fields + Tasks |
| <img src="images/faas.svg" alt="Functions architecture" width="100%" /> | <img src="images/kbrag.svg" alt="Knowledge Base RAG architecture" width="100%" /> | <img src="images/batch-inference.svg" alt="Batch Inference architecture" width="100%" /> |

Screenshots from the blog walkthrough for each use case:

| Capability | What you build | Screenshots |
|---|---|---|
| **Functions** | Secure web Functions invoked from Apex via External Services (`hello`, `accountCount`, `productCount`) | <img src="images/hellofunc.png" alt="DigitalOcean Functions hello" width="520" /> <img src="images/externalservicesfunctions.png" alt="External Service in Salesforce Setup" width="520" /> |
| **Knowledge Bases** | Upload a PDF in Salesforce, index it on DigitalOcean, ask grounded questions | <img src="images/adddoc.png" alt="Add a document" width="520" /> <img src="images/askdoc.png" alt="Ask Documents Q&A" width="520" /> <img src="images/dokbdash.png" alt="DigitalOcean Knowledge Base dashboard" width="520" /> |
| **Batch Inference** | Overnight feedback digest written back to Product2 summaries and Tasks | <img src="images/productfeedback.png" alt="Customer feedback related list" width="520" /> <img src="images/productdetails.png" alt="Product batch summary fields" width="520" /> <img src="images/batchinf.png" alt="DigitalOcean Batch Inference job queue" width="520" /> |

## Prerequisites

| Tool | Notes |
|------|--------|
| [Salesforce CLI](https://developer.salesforce.com/tools/salesforcecli) (`sf`) | Authenticated Dev Hub (`sf org list` shows a Dev Hub) |
| [doctl](https://docs.digitalocean.com/reference/doctl/) | `doctl auth init` + `doctl serverless install` |
| Node.js 18+ | OpenAPI / ECA bootstrap helpers |
| `openssl`, `jq`, `curl` | Secrets + Connect API helpers |

DigitalOcean account needs access to **Functions**, **Inference / Batch Inference**, and **Knowledge Bases** (Gradient AI).

Default scratch org alias used below: **`sf-do-sample`**.

## 1. Scratch Org

```bash
sf org create scratch \
  --definition-file config/project-scratch-def.json \
  --alias sf-do-sample \
  --set-default \
  --duration-days 7

# DigitalOcean project UUID (doctl projects list) — substituted into
# DigitalOcean_Config.Default via sfdx-project.json "replacements"
export DIGITALOCEAN_PROJECT_ID="$(doctl projects list --format ID --no-header | head -1)"

sf project deploy start --source-dir force-app --target-org sf-do-sample --wait 30
```

`DIGITALOCEAN_PROJECT_ID` is required for deploy: `sfdx-project.json` replaces `REPLACE_ME_DIGITALOCEAN_PROJECT_ID` in the custom metadata file with that env value (source on disk is unchanged).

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

## Layout

```text
.
├── force-app/          Salesforce metadata (Apex, LWC, NC/ES, objects, apps)
├── functions/          DigitalOcean Functions package (doctl deploy .)
├── data/               Product2 + Customer_Feedback__c seed
├── images/             Screenshots (Functions, KB, Batch)
├── scripts/            OpenAPI/ECA helpers + anonymous Apex
├── bin/                Happy-path wrappers (data, credentials, functions, kb, batch)
├── config/             Scratch org definition
├── env.example         Secrets template → copy to .env
└── README.md           This file
```

## Clean Up

- Scratch: `sf org delete scratch --target-org sf-do-sample --no-prompt`
- Functions namespace: `doctl serverless namespaces list` then delete the `sfdemo` namespace
- Knowledge Bases: delete KBs named/tagged `sf-do-sample` / `sf-do-sample-kb` in the DigitalOcean Control Panel (or Gradient API)
- Re-seed data only: `CLEAN=1 ./bin/data.sh`
