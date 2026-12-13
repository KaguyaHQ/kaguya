import assert from 'node:assert/strict'
import {readFile} from 'node:fs/promises'
import test from 'node:test'

const source = await readFile(new URL('../../assets/js/hooks/gallery.js', import.meta.url))
const Gallery = (await import(`data:text/javascript;base64,${source.toString('base64')}`)).default

test('a horizontal swipe forwards one navigation click and cancels the synthetic touch click', () => {
  let next = 0
  globalThis.Element = class {}
  globalThis.HTMLElement = class extends Element {}
  globalThis.document = new EventTarget()
  globalThis.requestAnimationFrame = () => {}
  const stage = new Element()
  stage.closest = selector => selector === '[data-media-stage]' ? stage : null
  const button = new HTMLElement()
  button.closest = () => null
  const root = Object.assign(new EventTarget(), {
    querySelector: selector => selector === '[data-modal-next]' ? button : null,
    querySelectorAll: () => []
  })
  button.click = () => {
    const click = new Event('click', {cancelable: true})
    Object.defineProperty(click, 'target', {value: button})
    root.dispatchEvent(click)
    if (!click.defaultPrevented && !click.cancelBubble) next++
  }
  const hook = {...Gallery, el: root}
  hook.mounted()
  try {
    hook._onTouchStart({target: stage, changedTouches: [{clientX: 300, clientY: 100}]})
    let prevented = false
    hook._onTouchEnd({changedTouches: [{clientX: 100, clientY: 110}], preventDefault() {prevented = true}})
    assert.equal(next, 1)
    assert.equal(prevented, true)
    hook._onTouchStart({target: stage, changedTouches: [{clientX: 300, clientY: 100}]})
    hook._onTouchEnd({changedTouches: [{clientX: 290, clientY: 250}], preventDefault() {assert.fail('vertical scrolling must not navigate')}})
    assert.equal(next, 1)
  } finally {hook.destroyed()}
})

test('next, previous and thumbnail clicks switch slides locally and wrap around', () => {
  globalThis.Element = class {
    constructor(attrs = {}) {
      this.attrs = {...attrs}
      this.dataset = {}
    }
    closest(selector) {
      const attr = selector.slice(1, -1)
      return attr in this.attrs || attr.replace('data-', '') in this.markers ? this : null
    }
    setAttribute(name, value) { this.attrs[name] = String(value) }
    removeAttribute(name) { delete this.attrs[name] }
    getAttribute(name) { return this.attrs[name] ?? null }
  }
  globalThis.HTMLElement = class extends Element {}
  globalThis.document = new EventTarget()
  globalThis.requestAnimationFrame = () => {}

  let root
  const click = target => root.dispatchEvent(Object.defineProperty(new Event('click'), 'target', {value: target}))
  const make = markers => {
    const element = Object.assign(new HTMLElement(), {markers, scrollIntoView() {}})
    element.click = () => click(element)
    return element
  }
  const urls = ['/a.webp', '/b.webp', '/c.webp']
  const thumbnails = urls.map((src, index) => {
    const thumb = make({'media-thumbnail': true})
    Object.assign(thumb.dataset, {mediaIndex: String(index), mediaSrc: src, mediaAlt: `Shot ${index + 1}`, mediaSelected: String(index === 0)})
    return thumb
  })
  const image = make({})
  image.setAttribute('src', urls[0])
  const counter = make({})
  counter.textContent = '1 of 3'
  const next = make({'modal-next': true})
  const previous = make({'modal-previous': true})
  const preloaded = []
  globalThis.Image = class { set src(value) { preloaded.push(value) } }

  root = Object.assign(new EventTarget(), {
    querySelector: selector => ({
      '[data-media-image]': image,
      '[data-media-counter]': counter,
      '[data-modal-next]': next,
      '[data-modal-previous]': previous,
      "[data-media-thumbnail][data-media-selected='true']": thumbnails.find(t => t.dataset.mediaSelected === 'true')
    })[selector] ?? null,
    querySelectorAll: selector => selector === '[data-media-thumbnail]' ? thumbnails : []
  })
  const hook = {...Gallery, el: root}
  hook.mounted()
  try {
    click(next)
    assert.equal(image.getAttribute('src'), '/b.webp')
    assert.equal(image.getAttribute('alt'), 'Shot 2')
    assert.equal(counter.textContent, '2 of 3')
    assert.deepEqual(thumbnails.map(t => t.dataset.mediaSelected), ['false', 'true', 'false'])
    assert.equal(thumbnails[1].getAttribute('aria-current'), 'true')
    assert.equal(thumbnails[0].getAttribute('aria-current'), null)
    assert.ok(preloaded.includes('/c.webp') && preloaded.includes('/a.webp'))

    click(previous)
    click(previous)
    assert.equal(image.getAttribute('src'), '/c.webp')
    assert.equal(counter.textContent, '3 of 3')

    click(thumbnails[0])
    assert.equal(image.getAttribute('src'), '/a.webp')
    assert.equal(counter.textContent, '1 of 3')

    hook._onKeyDown({key: 'ArrowRight', preventDefault() {}})
    assert.equal(counter.textContent, '2 of 3')
    hook._onKeyDown({key: 'ArrowLeft', preventDefault() {}})
    assert.equal(counter.textContent, '1 of 3')
  } finally {hook.destroyed()}
})
