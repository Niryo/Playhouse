import { createHighlighterCore } from 'shiki/core'
import { createJavaScriptRegexEngine } from 'shiki/engine/javascript'

export const highlighter=createHighlighterCore({
  engine:createJavaScriptRegexEngine(),
  themes:[import('shiki/themes/github-dark.mjs')],
  langs:[import('shiki/langs/typescript.mjs'),import('shiki/langs/javascript.mjs'),
    import('shiki/langs/python.mjs'),import('shiki/langs/swift.mjs'),
    import('shiki/langs/bash.mjs'),import('shiki/langs/json.mjs')]
})
const cache=new Map<string,string>()
export async function paint(node:HTMLElement){
  const h=await highlighter
  for(const code of node.querySelectorAll('pre code')){
    const lang=code.className.replace(/^language-/,'')
    if(!lang || !h.getLoadedLanguages().includes(lang)) continue
    const text=code.textContent || ''
    if(text.length>12000) continue
    const key=lang+'\n'+text
    if(!cache.has(key)){
      const {tokens}=h.codeToTokens(text,{lang,theme:'github-dark'})
      const fragment=document.createElement('div')
      tokens.forEach((line,i)=>{
        if(i) fragment.append('\n')
        for(const token of line){
          const span=document.createElement('span')
          span.textContent=token.content
          span.style.color=token.color || ''
          fragment.append(span)
        }
      })
      cache.set(key,fragment.innerHTML)
    }
    code.innerHTML=cache.get(key)!
  }
}
