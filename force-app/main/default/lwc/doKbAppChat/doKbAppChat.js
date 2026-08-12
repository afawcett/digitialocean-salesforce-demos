/* global marked */
import { LightningElement, track } from 'lwc'
import { loadScript } from 'lightning/platformResourceLoader'
import MARKED_JS from '@salesforce/resourceUrl/marked'
import getWorkspace from '@salesforce/apex/DigitalOceanAppPlatformKbChatController.getWorkspace'
import createAgentSession from '@salesforce/apex/DigitalOceanAppPlatformKbChatController.createAgentSession'

function escapeHtml(value) {
  return String(value || '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
}

export default class DoKbAppChat extends LightningElement {
  @track loading = true
  @track loadError = ''
  @track readyDocuments = []
  @track selectedDocumentId = ''
  @track question = ''
  @track messages = []
  @track asking = false
  @track statusLine = ''

  _chatByDocId = {}
  _sessionByDocId = {}
  _markedReady = false
  _markedLoading

  get hasReadyDocuments() {
    return this.readyDocuments && this.readyDocuments.length > 0
  }

  get askDisabled() {
    return (
      this.asking ||
      !this.selectedDocumentId ||
      !this.question ||
      !this.question.trim()
    )
  }

  get selectedDocumentLabel() {
    const doc = (this.readyDocuments || []).find((d) => d.id === this.selectedDocumentId)
    return doc ? doc.title : ''
  }

  get hasMessages() {
    return this.messages && this.messages.length > 0
  }

  connectedCallback() {
    this.ensureMarked()
    this.refreshWorkspace()
  }

  ensureMarked() {
    if (this._markedReady) {
      return Promise.resolve()
    }
    if (this._markedLoading) {
      return this._markedLoading
    }
    this._markedLoading = loadScript(this, MARKED_JS)
      .then(() => {
        if (typeof marked !== 'undefined' && typeof marked.setOptions === 'function') {
          marked.setOptions({
            gfm: true,
            breaks: true,
          })
        }
        this._markedReady = true
      })
      .catch(() => {
        // Chat still works; answers fall back to escaped plain text.
        this._markedReady = false
      })
    return this._markedLoading
  }

  markdownToRichHtml(markdown) {
    if (!markdown) {
      return ''
    }
    try {
      if (typeof marked !== 'undefined' && typeof marked.parse === 'function') {
        return marked.parse(markdown)
      }
    } catch {
      // Fall through to escaped plain text.
    }
    return escapeHtml(markdown).replace(/\n/g, '<br/>')
  }

  withAssistantText(msg, text) {
    return {
      ...msg,
      text,
      richHtml: this.markdownToRichHtml(text),
    }
  }

  refreshWorkspace() {
    this.loading = true
    this.loadError = ''
    return getWorkspace({ selectedDocumentId: this.selectedDocumentId || null })
      .then((state) => {
        const prevSelected = this.selectedDocumentId
        this.readyDocuments = (state.readyDocuments || []).map((doc) =>
          this.decorateReadyDoc(doc, state.selectedDocumentId)
        )
        this.selectedDocumentId = state.selectedDocumentId || ''
        if (this.selectedDocumentId !== prevSelected) {
          this.messages = this._chatByDocId[this.selectedDocumentId] || []
        }
      })
      .catch((err) => {
        this.loadError = this.reduceError(err)
      })
      .finally(() => {
        this.loading = false
      })
  }

  decorateReadyDoc(doc, selectedId) {
    return {
      ...doc,
      buttonVariant: doc.id === selectedId ? 'brand' : 'neutral',
      buttonLabel: doc.id === selectedId ? 'Selected' : 'Ask about this',
      rowClass:
        doc.id === selectedId
          ? 'doc-row doc-ready doc-selected slds-grid slds-grid_align-spread slds-grid_vertical-align-center'
          : 'doc-row doc-ready slds-grid slds-grid_align-spread slds-grid_vertical-align-center',
    }
  }

  handleSelectDocument(event) {
    const id = event.currentTarget.dataset.id
    if (!id || id === this.selectedDocumentId) {
      return
    }
    if (this.selectedDocumentId) {
      this._chatByDocId[this.selectedDocumentId] = this.messages
    }
    this.selectedDocumentId = id
    this.messages = this._chatByDocId[id] || []
    this.readyDocuments = this.readyDocuments.map((doc) =>
      this.decorateReadyDoc(doc, id)
    )
  }

  handleQuestionChange(event) {
    this.question = event.target.value
  }

  async ensureSession(knowledgeBaseUuid) {
    const existing = this._sessionByDocId[knowledgeBaseUuid]
    if (existing?.sessionId && existing?.browserToken && existing?.publicBaseUrl) {
      return existing
    }
    const created = await createAgentSession({ knowledgeBaseUuid })
    this._sessionByDocId[knowledgeBaseUuid] = created
    return created
  }

  async handleAsk() {
    const q = (this.question || '').trim()
    if (!q || this.asking || !this.selectedDocumentId) {
      return
    }
    this.asking = true
    this.statusLine = 'Starting agent session…'
    const assistantId = `${Date.now()}-a`
    this.messages = [
      ...this.messages,
      {
        id: `${Date.now()}-u`,
        role: 'You',
        cssClass: 'bubble bubble-user',
        text: q,
      },
      {
        id: assistantId,
        role: 'Assistant',
        cssClass: 'bubble bubble-assistant',
        text: '',
        richHtml: '',
        tools: [],
      },
    ]
    this.question = ''

    try {
      await this.ensureMarked()
      const session = await this.ensureSession(this.selectedDocumentId)
      const url = `${session.publicBaseUrl.replace(/\/$/, '')}/v1/sessions/${session.sessionId}/chat`
      const res = await fetch(url, {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${session.browserToken}`,
          'Content-Type': 'application/json',
          Accept: 'text/event-stream',
        },
        body: JSON.stringify({ message: q }),
      })
      if (!res.ok) {
        const errText = await res.text()
        throw new Error(`Agent HTTP ${res.status}: ${errText}`)
      }
      await this.consumeSse(res, assistantId)
      this._chatByDocId[this.selectedDocumentId] = this.messages
    } catch (err) {
      this.patchAssistant(assistantId, (msg) =>
        this.withAssistantText(
          msg,
          (msg.text || '') +
            (msg.text ? '\n\n' : '') +
            `Something went wrong: ${err.message || 'please try again.'}`
        )
      )
      this._chatByDocId[this.selectedDocumentId] = this.messages
      // Drop bad session so the next ask recreates it.
      delete this._sessionByDocId[this.selectedDocumentId]
    } finally {
      this.asking = false
      this.statusLine = ''
    }
  }

  async consumeSse(res, assistantId) {
    const reader = res.body.getReader()
    const decoder = new TextDecoder()
    let buffer = ''
    let eventName = 'message'
    while (true) {
      const { done, value } = await reader.read()
      if (done) break
      buffer += decoder.decode(value, { stream: true })
      const parts = buffer.split('\n')
      buffer = parts.pop() || ''
      for (const line of parts) {
        if (line.startsWith('event:')) {
          eventName = line.slice(6).trim()
          continue
        }
        if (line.startsWith('data:')) {
          const data = line.slice(5).trim()
          this.handleSseEvent(eventName, data, assistantId)
          eventName = 'message'
          continue
        }
        if (!line.trim()) {
          eventName = 'message'
        }
      }
    }
  }

  handleSseEvent(eventName, data, assistantId) {
    let payload = {}
    try {
      payload = JSON.parse(data)
    } catch {
      payload = { text: data }
    }
    if (eventName === 'status') {
      this.statusLine = payload.message || ''
      return
    }
    if (eventName === 'tool_start') {
      this.statusLine = `Tool: ${payload.name}`
      this.patchAssistant(assistantId, (msg) => ({
        ...msg,
        tools: [
          ...(msg.tools || []),
          {
            id: `${Date.now()}-${payload.name}`,
            label: `${payload.name}(${JSON.stringify(payload.args || {})})`,
          },
        ],
      }))
      return
    }
    if (eventName === 'tool_result') {
      this.statusLine = `Finished ${payload.name}`
      return
    }
    if (eventName === 'token') {
      const piece = payload.text || ''
      if (!piece) return
      this.patchAssistant(assistantId, (msg) =>
        this.withAssistantText(msg, (msg.text || '') + piece)
      )
      return
    }
    if (eventName === 'done') {
      this.statusLine = ''
      if (payload.answer && !this.messages.find((m) => m.id === assistantId)?.text) {
        this.patchAssistant(assistantId, (msg) =>
          this.withAssistantText(msg, payload.answer)
        )
      }
      return
    }
    if (eventName === 'error') {
      this.patchAssistant(assistantId, (msg) =>
        this.withAssistantText(
          msg,
          (msg.text || '') +
            (msg.text ? '\n\n' : '') +
            (payload.message || 'Agent error')
        )
      )
    }
  }

  patchAssistant(assistantId, mutator) {
    this.messages = this.messages.map((m) => (m.id === assistantId ? mutator(m) : m))
  }

  handleManualRefresh() {
    this.refreshWorkspace()
  }

  reduceError(err) {
    if (!err) {
      return 'Something went wrong. Please try again.'
    }
    if (Array.isArray(err.body)) {
      return err.body.map((e) => e.message).join(', ')
    }
    if (err.body && typeof err.body.message === 'string') {
      return err.body.message
    }
    return err.message || 'Something went wrong. Please try again.'
  }
}
