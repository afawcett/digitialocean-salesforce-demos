import { LightningElement, track } from 'lwc'
import { ShowToastEvent } from 'lightning/platformShowToastEvent'
import getWorkspace from '@salesforce/apex/DigitalOceanKbFileChatController.getWorkspace'
import ingestUploadedFile from '@salesforce/apex/DigitalOceanKbFileChatController.ingestUploadedFile'
import askQuestion from '@salesforce/apex/DigitalOceanKbFileChatController.askQuestion'

const REFRESH_MS = 8000

export default class DoKbFileChat extends LightningElement {
  @track loading = true
  @track loadError = ''
  @track readyDocuments = []
  @track pendingDocuments = []
  @track selectedDocumentId = ''
  @track question = ''
  @track messages = []
  @track asking = false

  @track uploading = false
  @track uploadFileName = ''
  @track uploadTitle = ''
  @track uploadMessage = ''
  @track uploadPercent = 0

  _refreshTimer
  _chatByDocId = {}

  get acceptedFormats() {
    return ['.pdf', '.txt', '.md', '.html', '.htm', '.csv', '.doc', '.docx']
  }

  get hasReadyDocuments() {
    return this.readyDocuments && this.readyDocuments.length > 0
  }

  get hasPendingDocuments() {
    return this.pendingDocuments && this.pendingDocuments.length > 0
  }

  get hasAnyDocuments() {
    return this.hasReadyDocuments || this.hasPendingDocuments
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

  get uploadProgressStyle() {
    return `width: ${this.uploadPercent || 0}%;`
  }

  get showUploadProgress() {
    return this.uploading
  }

  get hasMessages() {
    return this.messages && this.messages.length > 0
  }

  connectedCallback() {
    this.refreshWorkspace()
    this._refreshTimer = setInterval(() => this.refreshWorkspace(true), REFRESH_MS)
  }

  disconnectedCallback() {
    if (this._refreshTimer) {
      clearInterval(this._refreshTimer)
      this._refreshTimer = undefined
    }
  }

  refreshWorkspace(silent) {
    if (!silent) {
      this.loading = true
      this.loadError = ''
    }
    return getWorkspace({ selectedDocumentId: this.selectedDocumentId || null })
      .then((state) => {
        const prevSelected = this.selectedDocumentId
        const prevPendingIds = new Set((this.pendingDocuments || []).map((d) => d.id))
        this.readyDocuments = (state.readyDocuments || []).map((doc) =>
          this.decorateReadyDoc(doc, state.selectedDocumentId)
        )
        this.pendingDocuments = (state.pendingDocuments || []).map((doc) =>
          this.decoratePendingDoc(doc)
        )
        this.selectedDocumentId = state.selectedDocumentId || ''

        if (this.selectedDocumentId !== prevSelected) {
          this.messages = this._chatByDocId[this.selectedDocumentId] || []
        }

        if (silent && prevPendingIds.size) {
          const newlyReady = (this.readyDocuments || []).find((d) =>
            prevPendingIds.has(d.id)
          )
          if (newlyReady) {
            this.dispatchEvent(
              new ShowToastEvent({
                title: 'Document ready',
                message: `${newlyReady.title} is ready for questions.`,
                variant: 'success',
              })
            )
          }
        }
      })
      .catch((err) => {
        if (!silent) {
          this.loadError = this.reduceError(err)
        }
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
      isSelected: doc.id === selectedId,
      rowClass:
        doc.id === selectedId ? 'doc-row doc-ready doc-selected' : 'doc-row doc-ready',
    }
  }

  decoratePendingDoc(doc) {
    const pct = doc.progressPercent == null ? 40 : doc.progressPercent
    return {
      ...doc,
      progressStyle: `width: ${pct}%;`,
      cssClass: doc.cssClass || 'doc-row doc-preparing',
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

  handleUploadFinished(event) {
    const files = event.detail.files || []
    if (!files.length || this.uploading) {
      return
    }
    const uploaded = files[0]
    this.uploading = true
    this.uploadFileName = uploaded.name
    this.uploadTitle = 'Uploading your document'
    this.uploadMessage = 'Sending your file securely…'
    this.uploadPercent = 20

    ingestUploadedFile({ contentDocumentId: uploaded.documentId })
      .then((result) => {
        this.uploadFileName = result.fileName || uploaded.name
        this.uploadTitle = 'Document received'
        this.uploadMessage = 'Preparing it for questions…'
        this.uploadPercent = 55
        return this.refreshWorkspace(true)
      })
      .then(() => {
        this.uploading = false
        this.uploadPercent = 0
        this.uploadTitle = ''
        this.uploadMessage = ''
        this.dispatchEvent(
          new ShowToastEvent({
            title: 'Upload started',
            message: 'We’re preparing your document. Status updates below.',
            variant: 'info',
          })
        )
      })
      .catch((err) => {
        this.uploading = false
        this.uploadPercent = 0
        this.dispatchEvent(
          new ShowToastEvent({
            title: 'Upload failed',
            message: this.reduceError(err),
            variant: 'error',
            mode: 'sticky',
          })
        )
      })
  }

  handleQuestionChange(event) {
    this.question = event.target.value
  }

  handleAsk() {
    const q = (this.question || '').trim()
    if (!q || this.asking || !this.selectedDocumentId) {
      return
    }
    this.asking = true
    this.messages = [
      ...this.messages,
      {
        id: `${Date.now()}-u`,
        role: 'You',
        cssClass: 'bubble bubble-user',
        text: q,
      },
    ]
    this.question = ''

    askQuestion({ knowledgeBaseUuid: this.selectedDocumentId, question: q })
      .then((result) => {
        this.messages = [
          ...this.messages,
          {
            id: `${Date.now()}-a`,
            role: 'Assistant',
            cssClass: 'bubble bubble-assistant',
            text: result.answer || 'I couldn’t find an answer in that document.',
          },
        ]
        this._chatByDocId[this.selectedDocumentId] = this.messages
      })
      .catch(() => {
        this.messages = [
          ...this.messages,
          {
            id: `${Date.now()}-e`,
            role: 'Assistant',
            cssClass: 'bubble bubble-assistant',
            text: 'Something went wrong answering that question. Please try again.',
          },
        ]
        this._chatByDocId[this.selectedDocumentId] = this.messages
      })
      .finally(() => {
        this.asking = false
      })
  }

  handleManualRefresh() {
    this.refreshWorkspace(false)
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
