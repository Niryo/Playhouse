export async function benchmark(pane:HTMLElement,first:number,frame:()=>Promise<number>){
    const bottom=pane.scrollHeight-pane.clientHeight
    if(bottom<=0 || Math.abs(bottom-pane.scrollTop)>1) throw Error('Missed bottom')
    let last=await frame(), gaps=0, peak=0
    const times:number[]=[]
    for(let step=1;step<=720;step++){
      const y=step<=600?bottom*(1-step/600):step%2?bottom:0
      pane.scrollTop=y
      const now=await frame()
      if(Math.abs(pane.scrollTop-y)>1) throw Error('Scroll target missed')
      times.push(now-last)
      last=now
      peak=Math.max(peak,pane.querySelectorAll('article').length)
      for(const fraction of [.02,.5,.98]){
        if(!document.elementFromPoint(innerWidth/2,pane.getBoundingClientRect().top+pane.clientHeight*fraction)?.closest('article')) gaps++
      }
    }
    for(const segment of [times.slice(0,600),times.slice(600)]){
      console.log(segment.length,segment.reduce((a,b)=>a+b))
    }
    window.reader.done({first,bottom,gaps,peak,segments:[times.slice(0,600),times.slice(600)].map(t=>({
      fps:1000*t.length/t.reduce((a,b)=>a+b),p95:t.sort((a,b)=>a-b)[Math.floor(t.length*.95)],max:t.at(-1)
    }))})
}
