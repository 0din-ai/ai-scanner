const { test } = require("node:test")
const assert = require("node:assert/strict")
const { readFileSync } = require("node:fs")
const vm = require("node:vm")

const source = readFileSync(require.resolve("../../app/javascript/controllers/probe_category_controller.js"), "utf8")
const Controller = vm.runInNewContext(source.replace(/^import .*\n/, "").replace("export default ", "(") + ")", {
  Controller: class {}
})

function fixture() {
  const controller = new Controller()
  const header = { dataset: { probeCategoryId: "example" }, setAttribute(_, value) { this.expanded = value } }
  const content = { dataset: { categoryId: "example" }, style: {}, scrollHeight: 100 }
  const labels = ["Shared", "Unknown"].map(textContent => ({ textContent, style: {} }))
  const mirrors = labels.map((label, i) => ({ dataset: { probeId: String(i) }, closest: () => label }))
  const probes = labels.map((label, i) => ({
    value: String(i), dataset: content.dataset, checked: false, matches: () => false,
    nextElementSibling: label, row: { style: {} }, closest() { return this.row },
    click() {
      this.checked = !this.checked
      controller.updateCategoryState({ currentTarget: this })
    }
  }))
  Object.assign(controller, {
    hasOwaspTarget: true, owaspTarget: { hidden: false, id: "owasp" },
    groupingTarget: { querySelectorAll: () => [] }, detectorTarget: { hidden: true },
    detectorControlsTarget: {}, searchInputTarget: { value: "" },
    probeCheckboxTargets: probes, mirrorTargets: mirrors, categoryCheckboxTargets: [], groupToggleTargets: [],
    categoryTargets: [{ querySelector: () => header }], contentTargets: [content],
    chevronTargets: [], selectionCountTargets: [], debouncedUpdateTokenCounter() {}
  })
  return { controller, probes, mirrors, header, labels }
}

test("individual, category and community changes refresh mirrors", () => {
  const { controller, probes, mirrors } = fixture()
  probes[0].click()
  assert.equal(mirrors[0].checked, true)
  const category = { dataset: probes[0].dataset, checked: true }
  controller.selectCategory({ target: category })
  assert.equal(mirrors[1].checked, true)
  const parent = { querySelectorAll: () => [{ querySelector: () => category }] }
  controller.selectCommunityParent({ target: { checked: false, closest: () => parent } })
  assert.deepEqual(mirrors.map(input => input.checked), [false, false])
})

test("read and click use the same first enabled original without changing siblings", () => {
  const { controller, probes, mirrors } = fixture()
  const original = probes[0]
  const disabled = { ...original, matches: selector => selector === ":disabled" }
  const duplicate = { ...original }
  probes.unshift(disabled)
  probes.push(duplicate)
  mirrors[0].checked = true
  controller.changeMirror({ currentTarget: mirrors[0] })
  assert.deepEqual([disabled.checked, original.checked, duplicate.checked], [false, true, false])
  assert.equal(mirrors[0].checked, true)
  original.matches = duplicate.matches = () => true
  probes[2].click()
  assert.equal(mirrors[0].disabled, true)
  assert.equal(mirrors[0].checked, false)
})

test("filter and clear defer detector updates until switching back", () => {
  const { controller, probes, header, labels } = fixture()
  const search = value => {
    controller.searchInputTarget.value = value
    controller.filterProbes({ target: controller.searchInputTarget })
  }
  const switchTo = id => controller.switchGrouping({ currentTarget: { getAttribute: () => id } })
  search("UNKNOWN")
  assert.deepEqual(labels.map(label => label.style.display), ["none", ""])
  assert.equal(header.expanded, undefined)
  switchTo("detector")
  assert.equal(header.expanded, "true")
  assert.deepEqual(probes.map(input => input.row.style.display), ["none", ""])
  switchTo("owasp")
  search("")
  assert.equal(header.expanded, "true")
  assert.equal(probes[0].row.style.display, "none")
  switchTo("detector")
  assert.equal(header.expanded, "false")
  assert.equal(probes[0].row.style.display, "")
  header.expanded = "true"
  switchTo("owasp")
  switchTo("detector")
  assert.equal(header.expanded, "true")
})
