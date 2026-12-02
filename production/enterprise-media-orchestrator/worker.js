
const VERSION = "1.0.0";
const json = (data, status=200) => new Response(JSON.stringify(data), {status, headers:{"content-type":"application/json; charset=utf-8","cache-control":"no-store"}});
function authorized(request, env) { return Boolean(env.EVENT_INGEST_TOKEN && (request.headers.get("authorization")||"") === "Bearer " + env.EVENT_INGEST_TOKEN); }
async function sha256(value) { const b=await crypto.subtle.digest("SHA-256",new TextEncoder().encode(value)); return [...new Uint8Array(b)].map(x=>x.toString(16).padStart(2,"0")).join(""); }
export default {
 async fetch(request, env) {
  const url=new URL(request.url), path=url.pathname;
  if(request.method==="GET" && path==="/health") return json({service:"knockout-enterprise-event-engine",version:VERSION,status:"LIVE",environment:"production",database:"12roundsmedia",queue:"enterprise-media-events-production",external_partner_dispatch:"gated_by_verified_capability_and_credentials",timestamp:new Date().toISOString()});
  if(!authorized(request,env)) return json({error:"unauthorized"},401);
  if(request.method==="GET" && path==="/v1/hfa/opportunities") {
   const r=await env.DB.prepare("SELECT agreement_id,agreement_title,portal_section,portal_display_date,participation_status,action_required,source_portal,captured_at FROM hfa_agreement_opportunities ORDER BY action_required DESC, portal_section, agreement_title").all();
   return json({items:r.results||[],count:(r.results||[]).length,source:"HFA Agreements Portal data supplied by publisher"});
  }
  if(request.method==="GET" && path==="/v1/partners") {
   const r=await env.DB.prepare("SELECT partner_id,partner_name,vertical,partner_role,owner_entity,commercial_trigger,integration_class,integration_status,submission_url,api_docs_url FROM enterprise_partner_registry ORDER BY vertical,partner_name").all();
   return json({items:r.results||[],count:(r.results||[]).length});
  }
  if(request.method==="GET" && path==="/v1/events") {
   const limit=Math.min(100,Math.max(1,Number(url.searchParams.get("limit")||50)));
   const r=await env.DB.prepare("SELECT event_id,event_type,source_system,partner_id,status,attempts,last_error,received_at,processed_at FROM enterprise_workflow_events ORDER BY received_at DESC LIMIT ?").bind(limit).all();
   return json({items:r.results||[],count:(r.results||[]).length});
  }
  if(request.method==="POST" && path==="/v1/events") {
   let body; try { body=await request.json(); } catch { return json({error:"invalid_json"},400); }
   if(!body || typeof body.event_type!=="string" || typeof body.source_system!=="string") return json({error:"event_type_and_source_system_required"},400);
   const payload=body.payload && typeof body.payload==="object" ? body.payload : {};
   const idem=String(body.idempotency_key||"").trim() || await sha256(JSON.stringify({event_type:body.event_type,source_system:body.source_system,payload}));
   const eventId="evt_"+(await sha256(idem)).slice(0,32), correlation=String(body.correlation_id||eventId);
   const record={event_id:eventId,idempotency_key:idem,event_type:body.event_type,source_system:body.source_system,partner_id:body.partner_id?String(body.partner_id):null,correlation_id:correlation,payload_json:JSON.stringify(payload)};
   const existing=await env.DB.prepare("SELECT event_id,status FROM enterprise_workflow_events WHERE idempotency_key=?").bind(idem).first();
   if(existing) return json({status:"DUPLICATE",event_id:existing.event_id,workflow_status:existing.status},200);
   await env.DB.batch([
    env.DB.prepare("INSERT INTO enterprise_workflow_events (event_id,idempotency_key,event_type,source_system,partner_id,correlation_id,payload_json,status) VALUES(?,?,?,?,?,?,?,'QUEUED')").bind(record.event_id,record.idempotency_key,record.event_type,record.source_system,record.partner_id,record.correlation_id,record.payload_json),
    env.DB.prepare("INSERT INTO enterprise_api_outbox (outbox_id,idempotency_key,event_id,payload_json,status) VALUES(?,?,?,?, 'PENDING')").bind("obx_"+eventId,idem,eventId,JSON.stringify(record))
   ]);
   try {
    await env.MEDIA_EVENTS.send(record);
    await env.DB.prepare("UPDATE enterprise_api_outbox SET status='QUEUED',attempts=attempts+1,updated_at=CURRENT_TIMESTAMP WHERE idempotency_key=?").bind(idem).run();
    return json({status:"QUEUED",event_id:eventId,idempotency_key:idem},202);
   } catch(err) {
    await env.DB.prepare("UPDATE enterprise_api_outbox SET status='RETRY',last_error=?,next_attempt_at=datetime('now','+1 minute'),updated_at=CURRENT_TIMESTAMP WHERE idempotency_key=?").bind(String(err).slice(0,500),idem).run();
    return json({status:"PERSISTED_QUEUE_RETRY",event_id:eventId,idempotency_key:idem},202);
   }
  }
  return json({error:"not_found"},404);
 },
 async scheduled(controller, env) {
  const rows=await env.DB.prepare("SELECT outbox_id,idempotency_key,event_id,payload_json FROM enterprise_api_outbox WHERE status IN ('PENDING','RETRY') AND (next_attempt_at IS NULL OR next_attempt_at<=CURRENT_TIMESTAMP) ORDER BY created_at LIMIT 100").all();
  for(const row of rows.results||[]) {
   try {
    await env.MEDIA_EVENTS.send(JSON.parse(row.payload_json));
    await env.DB.prepare("UPDATE enterprise_api_outbox SET status='QUEUED',attempts=attempts+1,last_error=NULL,next_attempt_at=NULL,updated_at=CURRENT_TIMESTAMP WHERE outbox_id=?").bind(row.outbox_id).run();
   } catch(err) {
    await env.DB.prepare("UPDATE enterprise_api_outbox SET status='RETRY',attempts=attempts+1,last_error=?,next_attempt_at=datetime('now','+2 minutes'),updated_at=CURRENT_TIMESTAMP WHERE outbox_id=?").bind(String(err).slice(0,500),row.outbox_id).run();
   }
  }
 },
 async queue(batch, env) {
  for(const msg of batch.messages) {
   const e=msg.body||{};
   try {
    await env.DB.prepare("UPDATE enterprise_workflow_events SET status='PROCESSING',attempts=attempts+1 WHERE event_id=?").bind(e.event_id).run();
    if(e.partner_id) {
     const cap=await env.DB.prepare("SELECT r.partner_name,r.integration_status,c.capability_code,c.endpoint_or_feed,c.verification_status,c.auth_method FROM enterprise_partner_registry r JOIN enterprise_partner_capabilities c ON c.partner_id=r.partner_id WHERE r.partner_id=? AND c.capability_code=? LIMIT 1").bind(e.partner_id,String(e.capability_code||"EVENT_CALLBACK")).first();
     if(!cap || cap.integration_status!=="ACTIVE" || cap.verification_status!=="PUBLIC_API_VERIFIED" || !cap.endpoint_or_feed || !String(cap.endpoint_or_feed).startsWith("https://") || (cap.auth_method && cap.auth_method!=="NONE")) {
      await env.DB.prepare("INSERT INTO enterprise_api_attempts(attempt_id,event_id,partner_id,capability_code,direction,endpoint,outcome,error_class,finished_at) VALUES(?,?,?,?, 'OUTBOUND',?,'BLOCKED','PARTNER_API_NOT_VERIFIED',CURRENT_TIMESTAMP)").bind(crypto.randomUUID(),e.event_id,e.partner_id,String(e.capability_code||"EVENT_CALLBACK"),cap?.endpoint_or_feed||null).run();
      await env.DB.prepare("UPDATE enterprise_workflow_events SET status='WAITING_CREDENTIALS',last_error='No verified public endpoint and credential-free capability configured' WHERE event_id=?").bind(e.event_id).run();
      await env.DB.prepare("UPDATE enterprise_api_outbox SET status='BLOCKED',updated_at=CURRENT_TIMESTAMP WHERE event_id=?").bind(e.event_id).run();
      msg.ack(); continue;
     }
     const reqBody=JSON.stringify(e.payload||{}), reqHash=await sha256(reqBody), attemptId=crypto.randomUUID();
     await env.DB.prepare("INSERT INTO enterprise_api_attempts(attempt_id,event_id,partner_id,capability_code,direction,endpoint,request_sha256,outcome) VALUES(?,?,?,?, 'OUTBOUND',?,?,'STARTED')").bind(attemptId,e.event_id,e.partner_id,cap.capability_code,cap.endpoint_or_feed,reqHash).run();
     const res=await fetch(cap.endpoint_or_feed,{method:"POST",headers:{"content-type":"application/json","idempotency-key":e.idempotency_key,"x-correlation-id":e.correlation_id},body:reqBody,signal:AbortSignal.timeout(10000)});
     const text=(await res.text()).slice(0,3000);
     await env.DB.prepare("UPDATE enterprise_api_attempts SET response_status=?,response_sha256=?,outcome=?,finished_at=CURRENT_TIMESTAMP WHERE attempt_id=?").bind(res.status,await sha256(text),res.ok?"SUCCEEDED":"FAILED",attemptId).run();
     if(!res.ok) throw new Error("PARTNER_HTTP_"+res.status);
    }
    await env.DB.prepare("UPDATE enterprise_workflow_events SET status='SUCCEEDED',last_error=NULL,processed_at=CURRENT_TIMESTAMP WHERE event_id=?").bind(e.event_id).run();
    await env.DB.prepare("UPDATE enterprise_api_outbox SET status='SENT',updated_at=CURRENT_TIMESTAMP WHERE event_id=?").bind(e.event_id).run();
    msg.ack();
   } catch(err) {
    await env.DB.prepare("UPDATE enterprise_workflow_events SET status='RETRY',last_error=? WHERE event_id=?").bind(String(err).slice(0,1000),e.event_id).run().catch(()=>{});
    await env.DB.prepare("UPDATE enterprise_api_outbox SET status='RETRY',last_error=?,next_attempt_at=datetime('now','+2 minutes'),updated_at=CURRENT_TIMESTAMP WHERE event_id=?").bind(String(err).slice(0,1000),e.event_id).run().catch(()=>{});
    msg.retry({delaySeconds:60});
   }
  }
 }
};
