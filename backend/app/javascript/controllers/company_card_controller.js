import { Controller } from "@hotwired/stimulus"

// A company's card in Today (#1065): "Wrong" or "Add" opens the field's input in place; Save shows what was
// typed. Nothing is sent until Create, which carries every opened input.
export default class extends Controller {
  static targets = ["field"]

  edit(event) {
    const { shown, editor, input } = this.parts(event)
    shown.hidden = true
    editor.hidden = false
    input.disabled = false
    input.focus()
  }

  save(event) {
    const { shown, editor, input } = this.parts(event)
    const value = input.value.trim()
    const text = shown.querySelector(".nd-facts__value")
    text.textContent = value || "Left out"
    text.classList.toggle("text-ink-muted", !value)
    editor.hidden = true
    shown.hidden = false
    shown.querySelector("button").focus()
  }

  parts(event) {
    const field = this.fieldTargets.find((target) => target.contains(event.target))
    return {
      shown: field.querySelector('[data-part="shown"]'),
      editor: field.querySelector('[data-part="editor"]'),
      input: field.querySelector("input, textarea")
    }
  }
}
