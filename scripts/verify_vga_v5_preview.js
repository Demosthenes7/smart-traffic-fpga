async (page) => {
  const fail = message => { throw new Error(message); };
  const errors=[];
  page.on('pageerror', error => errors.push(error.message));
  const dataset=JSON.parse(await page.locator('#scenario-data').textContent());
  if(dataset.length!==13)fail('Expected 13 preview groups');
  let sampled=0;
  for(const scene of dataset){
    await page.locator('#scenario').selectOption(scene.name);
    await page.locator('#frame-image').evaluate(img=>img.decode());
    if(!(await page.locator('#frame-label').textContent()).includes(String(scene.frames[0].frame).padStart(3,'0')))fail('First frame mismatch: '+scene.name);
    if(scene.frames.length>1){
      await page.locator('#next').click();
      if(!(await page.locator('#frame-image').getAttribute('src')).endsWith(scene.frames[1].png))fail('Next-frame mismatch');
      await page.locator('#previous').click();
      await page.locator('#frame-index').focus();
      await page.keyboard.press('End');
      if(!(await page.locator('#frame-image').getAttribute('src')).endsWith(scene.frames.at(-1).png))fail('Slider keyboard navigation mismatch');
    }else if(!(await page.locator('#play').isDisabled()))fail('Single-frame play must be disabled');
    sampled+=scene.frames.length;
  }
  const files=dataset.flatMap(s=>s.frames.map(f=>'../evidence/revision_20261207_175328/motion/'+f.png));
  const decoded=await page.evaluate(async files=>Promise.all(files.map(src=>new Promise(resolve=>{const img=new Image();img.onload=()=>resolve({ok:img.naturalWidth===640&&img.naturalHeight===480});img.onerror=()=>resolve({ok:false});img.src=src;}))),files);
  if(sampled!==60 || decoded.some(r=>!r.ok))fail('Raster asset load/dimension failure');
  await page.locator('#scenario').selectOption('vehicle_phase1');
  await page.locator('#play').click();
  await page.waitForFunction(()=>Number(document.getElementById('frame-index').value)>0);
  if(await page.locator('#play').textContent()!=='暂停')fail('Sample playback not running');
  await page.locator('#play').click();
  const buttons=page.locator('[data-animation]');
  let movingGIFs=0;
  for(let i=0;i<await buttons.count();i++){
    const button=buttons.nth(i),img=button.locator('xpath=ancestor::article').locator('img');
    await button.click();await img.evaluate(el=>el.decode());
    if(!(await img.getAttribute('src')).endsWith('.gif'))fail('GIF not selected');
    const before=await img.screenshot();
    await page.waitForTimeout(300);
    const after=await img.screenshot();
    if(before.equals(after))fail('GIF frames did not change');
    movingGIFs++;
    await button.click();
    if(!(await img.getAttribute('src')).endsWith('.png'))fail('GIF pause did not restore still');
  }
  const links=await page.locator('a[href]').evaluateAll(as=>as.map(a=>a.getAttribute('href')).filter(h=>!h.startsWith('#')));
  for(const href of links){const response=await page.request.get(new URL(href,page.url()).href);if(!response.ok())fail('Linked artifact unavailable: '+href);}
  const widths=[];
  await page.locator('#scenario').selectOption('vehicle_phase1');
  for(let i=0;i<5;i++)await page.locator('#frame-index').press('ArrowRight');
  for(const width of [1440,768,390]){
    await page.setViewportSize({width,height:width===390?844:1100});
    const bounds=await page.evaluate(()=>({width:innerWidth,scroll:document.documentElement.scrollWidth}));
    if(bounds.scroll>bounds.width)fail('Horizontal document overflow at '+width);
    const ratios=await page.locator('img').evaluateAll(imgs=>imgs.map(img=>{const r=img.getBoundingClientRect();return r.width/r.height;}));
    if(ratios.some(r=>Math.abs(r-4/3)>0.01))fail('RTL frame display aspect ratio changed at '+width);
    widths.push(width);
    if(width===1440)await page.screenshot({path:'output/playwright/vga-v5-desktop.png',fullPage:true});
    if(width===390)await page.screenshot({path:'output/playwright/vga-v5-mobile.png',fullPage:true});
  }
  const legacy=new URL('intersection.html',page.url()).href;
  await page.goto(legacy);
  const note=page.locator('[data-vga-v5-notice]');
  if(!(await note.textContent()).includes('历史浏览器示意回放'))fail('Historical preview label missing');
  await note.locator('a').click();
  await page.locator('#scenario-data').waitFor({state:'attached'});
  if(errors.length)fail('Browser script errors: '+errors.join(';'));
  return {status:'pass',preview:'preview/vga-v5.html',engine:'Microsoft Edge / Playwright CLI',scenario_groups:13,traffic_groups:7,raster_images_decoded:60,animated_gifs_verified:movingGIFs,checks:['scenario selection','previous/next frame','range keyboard navigation','sample playback','animated GIF motion and pause','all linked artifacts available','no browser script errors','responsive document width and 4:3 frame display','historical page label and V5 return link'],viewport_widths:widths,screenshots:['output/playwright/vga-v5-desktop.png','output/playwright/vga-v5-mobile.png'],history_page:'preview/intersection.html',evidence_class:'real RTL pixel exports; controlled scene stimuli; controller integration documented separately'};
}
