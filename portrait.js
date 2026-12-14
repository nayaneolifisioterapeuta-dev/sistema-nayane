// Layout prepared for the exact photograph supplied by Nayane, named nayane.jpg.
const watch = new MutationObserver(()=>{
  document.querySelectorAll('img[src="logo.png"]').forEach(im=>im.src=window.NAYANE_LOGO);
  const pane=document.querySelector('.public');
  if(!pane||pane.querySelector('.portrait'))return;
  const side=document.createElement('aside');side.className='portrait';
  side.innerHTML='<div class="portrait-image"><img src="nayane.jpg" alt="Retrato profissional de Nayane Oliveira"></div><h2>Nayane Oliveira</h2><p>Fisioterapia Integrada</p>';
  side.querySelector('img').addEventListener('error',e=>{e.target.hidden=true;side.querySelector('.portrait-image').classList.add('photo-missing')},{once:true});
  pane.prepend(side);
});watch.observe(document.getElementById('app'),{childList:true,subtree:true});
