import {_electron} from 'playwright'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'

const app=await _electron.launch({args:['.']})
try {
  const page=await app.firstWindow()
  page.on('pageerror',console.error)
  const board=page.locator('.columns')
  await board.waitFor()
  const original=await board.elementHandle()
  await page.screenshot({path:'out/board.png'})
  for(const [i,name] of ['conversation','linux'].entries()){
    const rows=JSON.parse(readFileSync('fixtures/'+name+'.json','utf8'))
    assert(rows.length>=(i?600:1600))
    await board.locator('button').nth(i).click()
    await page.locator('main article').first().waitFor()
    await page.waitForFunction(()=>!document.querySelector('main > p'))
    assert((await page.locator('aside').innerText()).includes('/ '+rows.length+' ·'))
    assert(await page.locator('main').evaluate(el=>el.scrollHeight>el.clientHeight && Math.abs(el.scrollHeight-el.scrollTop-el.clientHeight)<2))
    assert(await page.locator('main article').count()<50)
    await page.screenshot({path:'out/'+name+'.png'})
    const visible=()=>document.elementFromPoint(innerWidth/2,innerHeight/2)?.closest('article')?.textContent
    const bottom=await page.evaluate(visible)
    assert(bottom)
    await page.locator('main').evaluate(el=>el.scrollTop=0)
    await page.waitForFunction(old=>{
      const current=document.elementFromPoint(innerWidth/2,innerHeight/2)?.closest('article')?.textContent
      return document.querySelector('main').scrollTop===0 && current && current!==old
    },bottom)
    if(i) await page.keyboard.press('Escape')
    else await page.getByText('← Board').click()
    await board.waitFor()
    assert(await original.evaluate(el=>el.isConnected))
    console.log(name,rows.length,'passed')
  }
} finally {
  await app.close()
}
