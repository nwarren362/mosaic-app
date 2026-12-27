// Isolated disposable application + native PostgreSQL/PostgREST. Never copies .env.local.
import {spawn} from 'node:child_process';
import {mkdtemp,cp,symlink,writeFile,readFile,rm} from 'node:fs/promises';
import {resolve} from 'node:path';
const repo=resolve('.'),root=await mkdtemp('/private/tmp/mosaic-workflow-ui-');
let backend,dev,stopping=false;
async function stop(){if(stopping)return;stopping=true;dev?.kill('SIGTERM');backend?.kill('SIGTERM');await rm(root,{recursive:true,force:true});}
try{
 for(const name of ['src','public','tsconfig.json','package.json'])await cp(resolve(repo,name),resolve(root,name),{recursive:true});
 await symlink(resolve(repo,'node_modules'),resolve(root,'node_modules'));await writeFile(resolve(root,'next.config.ts'),'export default {reactCompiler:true};');
 backend=spawn(process.execPath,['scripts/db/serve-gig-archive-fixture.mjs','--core-lifecycle','--membership','--workflow-recovery'],{stdio:['ignore','pipe','inherit']});
 const envPath=await new Promise((resolve,reject)=>{let output='';backend.stdout.on('data',chunk=>{output+=chunk;const match=output.match(/Client env: (.+client-env.json)/);if(match)resolve(match[1]);});backend.once('exit',code=>reject(Error('Sample backend exited '+code)));});
 const config=JSON.parse(await readFile(envPath,'utf8'));
 dev=spawn(process.execPath,[resolve(repo,'node_modules/next/dist/bin/next'),'dev',root,'--webpack','--port','3001','--hostname','127.0.0.1'],{stdio:'inherit',env:{...process.env,NEXT_PUBLIC_SUPABASE_URL:config.url,NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY:config.anon,NEXT_PUBLIC_SUPABASE_ANON_KEY:'',SUPABASE_SECRET_KEY:'',SUPABASE_SERVICE_ROLE_KEY:'',CONTACT_EMAIL_SENDING_ENABLED:'false',EMAIL_CONNECTION_CHECKS_ENABLED:'false',RESEND_API_KEY:''}});
 for(const sig of ['SIGINT','SIGTERM'])process.on(sig,()=>void stop());dev.once('exit',()=>void stop());
 console.log('Workflow sample app: http://localhost:3001/login — agent1@example.test / test. Normal port 3000 unchanged; no shared data or mail.');
}catch(error){await stop();throw error;}
