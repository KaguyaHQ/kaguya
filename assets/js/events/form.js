window.addEventListener("phx:kaguya:submit-form", ({detail}) => {
  if (!detail?.selector) return

  const form = document.querySelector(detail.selector)
  if (!form) return

  if (typeof form.requestSubmit === "function") form.requestSubmit()
  else form.submit()
})

// Search boxes that live inside an edit form: Enter would otherwise trigger the
// browser's implicit submit and save the whole form. Mark them with
// data-enter-no-submit. IME composition (e.g. Japanese input) keeps its Enter.
document.addEventListener("keydown", event => {
  if (event.key !== "Enter" || event.isComposing) return
  if (!event.target?.matches?.("input[data-enter-no-submit]")) return
  event.preventDefault()
})
