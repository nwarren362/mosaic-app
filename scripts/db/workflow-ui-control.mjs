// Fixed controls for the disposable workflow fixture only; never contacts hosted services.
import {readdir,readFile} from 'node:fs/promises';
import {execFileSync} from 'node:child_process';
const mode=process.argv[2];
if(['pass','fail'].includes(mode)){
 const r=await fetch('http://127.0.0.1:55480/fixture-workflow/'+mode,{method:'POST'});if(!r.ok)throw Error('Fixture control failed');console.log(await r.text());
}else if(mode==='state'){
 const roots=(await readdir('/private/tmp')).filter(n=>n.startsWith('mosaic-gig-ui-'));if(roots.length!==1)throw Error('Expected one isolated gig fixture');
 const c=JSON.parse(await readFile('/private/tmp/'+roots[0]+'/client-env.json','utf8'));
 const sql="select json_build_object('task',(select row_to_json(t) from (select summary,due_at,escalated_at,completed_at,metadata from public.activity_log where id='00000000-0000-4000-8000-000000000601')t),'requests',(select json_agg(changes) from public.task_operation_receipts),'events',(select count(*) from public.workflow_events where event_type='task.escalated'))";
 console.log(execFileSync('/opt/homebrew/opt/postgresql@17/bin/psql',['-X','-qAt','-h',c.socket,'-U','fixture_owner','-d','postgres','-v','ON_ERROR_STOP=1','-c',sql],{encoding:'utf8'}));
}else throw Error('Use pass, fail or state');
