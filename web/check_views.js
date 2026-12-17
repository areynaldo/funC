// Every pair of views, through the browser module: each example is written in every view, read back from it in every other,
// and has to come out as the same canonical program, and compile as C89. The same check the playground relies on.
//   node web/check_views.js <folder with func.js, func.wasm and examples.js>
// A mismatch exits with 1.
const fs=require('fs');
const dir=(process.argv[2]||'web/')+'/';
const root=require('path').resolve(__dirname,'..')+'/';
global.window=global;
eval(fs.readFileSync(dir+'func.js','utf8'));
eval(fs.readFileSync(dir+'examples.js','utf8').replace(/^const /m,'var '));
(async()=>{
 const F=global.FuncLanguage||(typeof module!=='undefined'&&module.exports.FuncLanguage);
 global.fetch=async()=>({arrayBuffer:async()=>fs.readFileSync(dir+'func.wasm')});
 global.WebAssembly.instantiateStreaming=undefined;
 const f=await F.load('x');
 const names=f.syntaxes().map(s=>s.name||s);
 console.log(names.join(' '));
 const ex=(global.FuncExamples);
 const srcs=ex.map(e=>({title:e.name,src:e.source,from:e.syntax||'odin'}));
 srcs.push({title:'showcase',src:fs.readFileSync(root+'examples/showcase.func','utf8'),from:'func'});
 let bad=0,n=0;
 for(const s of srcs){
  const canon=f.convert(s.src,s.from,'func');
  if(canon.problems.length){console.log('SOURCE PROBLEMS',s.title,JSON.stringify(canon.problems).slice(0,200));if(s.title!=='A mistake')bad++;continue}
  const cc=f.convert(s.src,s.from,'c89');
  if(cc.problems.length&&s.title!=='A mistake'){bad++;console.log('C PROBLEMS',s.title,JSON.stringify(cc.problems).slice(0,200))}
  for(const a of names)for(const b of names){
   n++;
   const va=f.convert(canon.text,'func',a);
   const vb=f.convert(va.text,a,b);
   const back=f.convert(vb.text,b,'func');
   if(va.problems.length||vb.problems.length||back.problems.length||back.text!==canon.text){bad++;console.log('MISMATCH',s.title,a,'->',b,JSON.stringify([va.problems,vb.problems,back.problems]).slice(0,160));}
  }
 }
 console.log('pairs',n,'bad',bad);process.exit(bad?1:0);
})();
