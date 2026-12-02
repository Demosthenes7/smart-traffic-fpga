// Rebuild the FPGA artwork from the approved browser scene. Requires Playwright/Edge.
const fs = require('fs');
const path = require('path');
const {chromium} = require(process.env.PLAYWRIGHT_MODULE || 'playwright');
(async () => {
 const root=path.resolve(__dirname,'..');
 let html=fs.readFileSync(path.join(root,'preview/intersection.html'),'utf8');
 const hook=`
 window.exportBoardScene = () => {
   const c=document.createElement('canvas'); c.width=480;c.height=370;
   ctx=c.getContext('2d');const map=colors.daytime;paintRoad(map);
   vehicleSignals.forEach(s=>drawVehicleSignal(s,0,0,0,map));
   pedestrianSignals.forEach(([x,y])=>drawPedestrianSignal(x,y,false,map));
   const rgb=Array.from(ctx.getImageData(0,0,480,370).data);
   ctx.clearRect(0,0,480,370);
   const tags=new Array(480*370).fill(0);
   function mask(tag,draw) {
     ctx.clearRect(0,0,480,370);draw();
     const image=ctx.getImageData(0,0,480,370).data;
     for(let i=0;i<tags.length;i++) if(image[4*i+3]>127) tags[i]=tag;
   }
   vehicleSignals.forEach((s,i)=>{
     for(let slot=0;slot<3;slot++){
       const x=s.x+(s.vertical?10.5:9.5+slot*16);
       const y=s.y+(s.vertical?8+slot*16:10.5);
       mask(i*4+slot+1,()=>dot(x,y,5.5,'white'));
       if(slot===2){
         mask(21+i,()=>{ctx.save();ctx.translate(x,y);ctx.rotate(s.turnRotation||0);
           leftArrow(0,0,'white');ctx.restore();});
         // Pixels common to the arrow and circle light for either service.
         for(let py=0;py<370;py++)for(let px=0;px<480;px++){
           const k=py*480+px;
           if(tags[k]===21+i && (px+.5-x)**2+(py+.5-y)**2<=5.5**2) tags[k]=i*4+4;
         }
       }
     }
   });
   pedestrianSignals.forEach(([x,y,d])=>{
     mask(d===1?17:19,()=>dot(x,y-5,3.8,'white'));
     mask(d===1?18:20,()=>dot(x,y+5,3.8,'white'));
   });
   return {rgb, tags};
 };
 `;
 html=html.replace('loadScene("1", 0);',hook+'\nloadScene("1", 0);');
 const browser=await chromium.launch({executablePath:process.env.EDGE_PATH||'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe',headless:true});
 try {
  const page=await browser.newPage({colorScheme:'light'});
  await page.setContent(html);const data=await page.evaluate(()=>window.exportBoardScene());
  const words=data.tags.map((tag,i)=>{
    const r=data.rgb[4*i],g=data.rgb[4*i+1],b=data.rgb[4*i+2];
    return ((tag<<8)|((r>>5)<<5)|((g>>5)<<2)|(b>>6)).toString(16).padStart(4,'0');
  });
  fs.writeFileSync(path.join(root,'assets/intersection.hex'),words.join('\n')+'\n');
  fs.writeFileSync(path.join(root,'assets/intersection.mif'),
    'WIDTH=16;\nDEPTH=177600;\nADDRESS_RADIX=UNS;\nDATA_RADIX=HEX;\nCONTENT BEGIN\n'+words.map((w,i)=>i+' : '+w+';').join('\n')+'\nEND;\n');
  console.log('Exported '+words.length+' pixels; tags '+[...new Set(data.tags)].sort((a,b)=>a-b));
 }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
