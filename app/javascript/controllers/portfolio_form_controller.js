import { Controller } from "@hotwired/stimulus"

// UI state only. Prices, weights, and trade recommendations are calculated by Rails.
export default class extends Controller {
  static targets = ["pending", "pendingMessage", "calculate", "proposal"]
  static values = { dirty: Boolean }

  connect() {
    if (this.dirtyValue) this.markDirty()
  }

  markDirty() {
    if (this.hasPendingTarget) this.pendingTarget.hidden = false
    this.pendingMessageTarget.hidden = false
    this.calculateTarget.disabled = true
    this.proposalTarget.hidden = true
  }
}
