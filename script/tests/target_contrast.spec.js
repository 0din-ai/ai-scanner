import { test, expect } from '@playwright/test'

// Run after npm run build:css. Load the vendor stylesheet last, as the scan form does.
test('target names stay readable before and during highlight', async ({ page }) => {
  await page.setContent(`
    <html class="dark"><body class="dark:text-gray-100">
      <select multiple class="targets-select"><option>Alpha</option><option>Bravo</option></select>
    </body></html>`)
  await page.addStyleTag({ path: 'app/assets/builds/application.css' })
  await page.addStyleTag({ path: 'public/css/choices.min.css' })
  await page.route('https://fixture.test/choices.js', route => route.fulfill({
    path: 'public/js/choices.js', headers: { 'Access-Control-Allow-Origin': '*' }
  }))
  await page.evaluate(async () => {
    const { default: Choices } = await import('https://fixture.test/choices.js')
    new Choices(document.querySelector('.targets-select'), { removeItemButton: true })
  })
  await page.locator('.choices__inner').click()
  const options = page.locator('[data-choice-selectable]')
  await options.nth(1).hover()
  await expect(options.nth(1)).toHaveClass(/is-highlighted/)

  const ratios = await options.evaluateAll(items => {
    // Canvas converts computed colors (including oklch) to sRGB.
    const ctx = document.createElement('canvas').getContext('2d')
    function luminance(color) {
      ctx.fillStyle = color
      ctx.fillRect(0, 0, 1, 1)
      const [r, g, b] = Array.from(ctx.getImageData(0, 0, 1, 1).data, byte => {
        const c = byte / 255
        return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4
      })
      return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }
    return items.map(item => {
      let background = item
      while (getComputedStyle(background).backgroundColor === 'rgba(0, 0, 0, 0)') {
        background = background.parentElement
      }
      const fg = luminance(getComputedStyle(item).color)
      const bg = luminance(getComputedStyle(background).backgroundColor)
      return (Math.max(fg, bg) + 0.05) / (Math.min(fg, bg) + 0.05)
    })
  })
  expect(ratios).toHaveLength(2)
  for (const ratio of ratios) expect.soft(ratio).toBeGreaterThanOrEqual(4.5)
})
