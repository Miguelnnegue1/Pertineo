"use strict";

const assert = require("node:assert/strict");
const http = require("node:http");
const path = require("node:path");
const fs = require("node:fs/promises");
const vm = require("node:vm");
const { once } = require("node:events");
const { test } = require("node:test");
const {
  createServer,
  assertSameOrigin,
  supabaseUrlForRequest,
  validateMessagePayload,
  isStatusExpired,
  createLiveKitAccessToken,
  validatedLiveKitUrl
} = require("./server");

const USER_ID = "7dc23d53-5fc4-4ea0-959e-763818ef245a";
const OTHER_USER_ID = "a10712a9-9b77-4f4f-9f88-6c8ce34f2792";
const GROUP_ID = "e87a4421-2db1-44ed-a20a-60382ab1bde2";
const LIVE_STREAM_ID = "b9ac6cb1-0b7b-4b9e-9e03-b75a1b99d9c2";
const UNRELATED_USER_ID = "ce8c10d1-f0a3-4f82-a01e-c9f07d4f7bd4";

test("LiveKit URL validation requires a secure WSS endpoint", () => {
  assert.equal(validatedLiveKitUrl("wss://pertineo.livekit.cloud"), "wss://pertineo.livekit.cloud");
  assert.equal(validatedLiveKitUrl("ws://127.0.0.1:7880"), "ws://127.0.0.1:7880");
  assert.throws(() => validatedLiveKitUrl("https://example.com"), /WSS/);
  assert.throws(() => validatedLiveKitUrl("ws://livekit.example.com"), /WSS/);
  assert.throws(() => validatedLiveKitUrl("wss://user:pass@livekit.example.com"), /WSS/);
});

test("group live stream host can publish, group member can only watch, and outsiders are denied", async t => {
  const provider={otherUserIsMember:true};
  const supabase=supabaseMockServer(provider);
  const supabaseUrl=await listen(supabase.server);
  const app=await createServer({
    supabaseUrl,
    supabaseAnonKey:"mock-public-anon-key",
    livekitUrl:"wss://pertineo-test.livekit.cloud",
    livekitApiKey:"pertineo-test-api-key",
    livekitApiSecret:"test-livekit-secret-that-is-long-enough-123456"
  });
  const appUrl=await listen(app);
  t.after(async()=>{await close(app);await close(supabase.server);});

  const started=await fetch(`${appUrl}/api/live-stream/start`,{
    method:"POST",headers:apiHeaders(appUrl,"valid-session-token-long"),
    body:JSON.stringify({groupId:GROUP_ID,title:"Directo de prueba"})
  });
  assert.equal(started.status,201);
  const host=await started.json();
  assert.equal(host.liveKitUrl,"wss://pertineo-test.livekit.cloud");
  assert.equal(host.isHost,true);
  const decode=token=>JSON.parse(Buffer.from(token.split(".")[1],"base64url").toString("utf8"));
  const hostClaims=decode(host.token);
  assert.equal(hostClaims.video.canPublish,true);
  assert.equal(hostClaims.video.canPublishData,true);

  const joined=await fetch(`${appUrl}/api/live-stream/join`,{
    method:"POST",headers:apiHeaders(appUrl,"other-valid-session-token-long"),
    body:JSON.stringify({streamId:host.streamId})
  });
  assert.equal(joined.status,200);
  const viewer=await joined.json();
  assert.equal(viewer.isHost,false);
  const viewerClaims=decode(viewer.token);
  assert.equal(viewerClaims.video.canPublish,false);
  assert.equal(viewerClaims.video.canPublishData,true,"los espectadores publican datos del chat, pero no audio ni vídeo");
  assert.equal(viewerClaims.video.canSubscribe,true);

  const outsider=await fetch(`${appUrl}/api/live-stream/join`,{
    method:"POST",headers:apiHeaders(appUrl,"unrelated-valid-session-token-long"),
    body:JSON.stringify({streamId:host.streamId})
  });
  assert.equal(outsider.status,403);

  const comment=await fetch(`${appUrl}/api/live-stream/chat`,{
    method:"POST",headers:apiHeaders(appUrl,"other-valid-session-token-long"),
    body:JSON.stringify({streamId:host.streamId,action:"send",type:"comment",content:"¡En directo!"})
  });
  assert.equal(comment.status,201);
  const chat=await fetch(`${appUrl}/api/live-stream/chat`,{
    method:"POST",headers:apiHeaders(appUrl,"valid-session-token-long"),
    body:JSON.stringify({streamId:host.streamId,action:"list"})
  });
  assert.equal(chat.status,200);
  assert.equal((await chat.json()).length,1);

  const ended=await fetch(`${appUrl}/api/live-stream/end`,{
    method:"POST",headers:apiHeaders(appUrl,"valid-session-token-long"),
    body:JSON.stringify({streamId:host.streamId})
  });
  assert.equal(ended.status,200);
  const rejoin=await fetch(`${appUrl}/api/live-stream/join`,{
    method:"POST",headers:apiHeaders(appUrl,"other-valid-session-token-long"),
    body:JSON.stringify({streamId:host.streamId})
  });
  assert.equal(rejoin.status,404);
});

test("group live-stream API remains disabled until LiveKit server credentials are configured", async t => {
  const supabase=supabaseMockServer();
  const supabaseUrl=await listen(supabase.server);
  const app=await createServer({supabaseUrl,supabaseAnonKey:"mock-public-anon-key"});
  const appUrl=await listen(app);
  t.after(async()=>{await close(app);await close(supabase.server);});

  const response=await fetch(`${appUrl}/api/live-stream/start`,{
    method:"POST",
    headers:apiHeaders(appUrl,"valid-session-token-long"),
    body:JSON.stringify({groupId:GROUP_ID,title:"Prueba de directo"})
  });
  assert.equal(response.status,503);
  assert.match((await response.json()).error,/LiveKit/);
});

test("LiveKit access tokens grant publishing only to the host and sign valid JWTs", () => {
  const {createHmac} = require("node:crypto");
  const config = {livekitEnabled:true,livekitApiKey:"pertineo-test-key",livekitApiSecret:"s".repeat(40)};
  const hostToken = createLiveKitAccessToken(config, USER_ID, "pertineo-room", {canPublish:true});
  const viewerToken = createLiveKitAccessToken(config, OTHER_USER_ID, "pertineo-room", {canPublish:false});
  const decode = token => {
    const [headerPart,payloadPart,signature] = token.split(".");
    const header = JSON.parse(Buffer.from(headerPart,"base64url").toString("utf8"));
    const payload = JSON.parse(Buffer.from(payloadPart,"base64url").toString("utf8"));
    const expected = createHmac("sha256",config.livekitApiSecret)
      .update(headerPart+"."+payloadPart).digest("base64url");
    assert.equal(signature,expected);
    assert.deepEqual(header,{alg:"HS256",typ:"JWT"});
    return payload;
  };
  const host = decode(hostToken);
  const viewer = decode(viewerToken);
  assert.equal(host.iss,config.livekitApiKey);
  assert.equal(host.sub,USER_ID);
  assert.equal(host.video.room,"pertineo-room");
  assert.equal(host.video.roomJoin,true);
  assert.equal(host.video.canPublish,true);
  assert.equal(host.video.canSubscribe,true);
  assert.equal(viewer.sub,OTHER_USER_ID);
  assert.equal(viewer.video.canPublish,false);
  assert.equal(viewer.video.canSubscribe,true);
  assert.ok(host.exp > Math.floor(Date.now()/1000));
});

test("live chat broadcasts only a refresh signal and renders messages read back from the server", async () => {
  const html=await fs.readFile(path.join(__dirname,"index.html"),"utf8");
  assert.match(html,/type:"pertineo-live-chat-update"/);
  assert.match(html,/packet\?\.type!=="pertineo-live-chat-update"/);
  assert.match(html,/void loadLiveChat\(credentials\.streamId\)/);
  assert.match(html,/async function publishLiveChatMessage\(\)/);
  assert.doesNotMatch(html,/type:"pertineo-live-chat",message/);
  assert.match(html,/appendLiveChatMessage\(message,liveChatHasLoaded\)/);
});

test("live stage requests require group membership, host approval and reserve at most eight guest places", async t => {
  const inviteeIds=Array.from({length:8},(_,index)=>`a0000000-0000-4000-8000-${String(index+1).padStart(12,"0")}`);
  const provider={otherUserIsMember:true,extraMembers:inviteeIds};
  const supabase=supabaseMockServer(provider);
  const supabaseUrl=await listen(supabase.server);
  const app=await createServer({
    supabaseUrl,supabaseAnonKey:"mock-public-anon-key",
    livekitUrl:"wss://pertineo-test.livekit.cloud",
    livekitApiKey:"pertineo-test-api-key",
    livekitApiSecret:"test-livekit-secret-that-is-long-enough-123456"
  });
  const appUrl=await listen(app);
  t.after(async()=>{await close(app);await close(supabase.server);});
  const started=await fetch(`${appUrl}/api/live-stream/start`,{
    method:"POST",headers:apiHeaders(appUrl,"valid-session-token-long"),
    body:JSON.stringify({groupId:GROUP_ID,title:"Mesa redonda"})
  });
  assert.equal(started.status,201);
  const host=await started.json();

  const requested=await fetch(`${appUrl}/api/live-stream/participant`,{
    method:"POST",headers:apiHeaders(appUrl,"other-valid-session-token-long"),
    body:JSON.stringify({streamId:host.streamId,action:"request"})
  });
  assert.equal(requested.status,200);
  assert.equal((await requested.json()).status,"pending");

  const beforeApproval=await fetch(`${appUrl}/api/live-stream/join`,{
    method:"POST",headers:apiHeaders(appUrl,"other-valid-session-token-long"),
    body:JSON.stringify({streamId:host.streamId})
  });
  assert.equal(beforeApproval.status,200);
  assert.equal((await beforeApproval.json()).isSpeaker,false,"una solicitud pendiente nunca habilita el micrófono o la cámara");

  const approved=await fetch(`${appUrl}/api/live-stream/participant`,{
    method:"POST",headers:apiHeaders(appUrl,"valid-session-token-long"),
    body:JSON.stringify({streamId:host.streamId,action:"approve",userId:OTHER_USER_ID})
  });
  assert.equal(approved.status,200);
  assert.equal((await approved.json()).status,"accepted");

  const afterApproval=await fetch(`${appUrl}/api/live-stream/join`,{
    method:"POST",headers:apiHeaders(appUrl,"other-valid-session-token-long"),
    body:JSON.stringify({streamId:host.streamId})
  });
  assert.equal(afterApproval.status,200);
  const speaker=await afterApproval.json();
  assert.equal(speaker.isSpeaker,true);
  assert.equal(speaker.isHost,false);
  const speakerClaims=JSON.parse(Buffer.from(speaker.token.split(".")[1],"base64url").toString("utf8"));
  assert.equal(speakerClaims.video.canPublish,true);

  const invited=await fetch(`${appUrl}/api/live-stream/participant`,{
    method:"POST",headers:apiHeaders(appUrl,"valid-session-token-long"),
    body:JSON.stringify({streamId:host.streamId,action:"invite",userId:inviteeIds[0]})
  });
  assert.equal(invited.status,200);
  assert.equal((await invited.json()).status,"invited");

  const outsiderInvite=await fetch(`${appUrl}/api/live-stream/participant`,{
    method:"POST",headers:apiHeaders(appUrl,"valid-session-token-long"),
    body:JSON.stringify({streamId:host.streamId,action:"invite",userId:UNRELATED_USER_ID})
  });
  assert.equal(outsiderInvite.status,403,"no se puede invitar a personas fuera del grupo");

  for (const userId of inviteeIds.slice(1,7)) {
    const response=await fetch(`${appUrl}/api/live-stream/participant`,{
      method:"POST",headers:apiHeaders(appUrl,"valid-session-token-long"),
      body:JSON.stringify({streamId:host.streamId,action:"invite",userId})
    });
    assert.equal(response.status,200);
  }
  const ninthGuest=await fetch(`${appUrl}/api/live-stream/participant`,{
    method:"POST",headers:apiHeaders(appUrl,"valid-session-token-long"),
    body:JSON.stringify({streamId:host.streamId,action:"invite",userId:inviteeIds[7]})
  });
  assert.equal(ninthGuest.status,409,"no se deben reservar más de ocho plazas adicionales");

  const outsiderRequest=await fetch(`${appUrl}/api/live-stream/participant`,{
    method:"POST",headers:apiHeaders(appUrl,"unrelated-valid-session-token-long"),
    body:JSON.stringify({streamId:host.streamId,action:"request"})
  });
  assert.equal(outsiderRequest.status,403);

  const migration=await fs.readFile(path.join(__dirname,"supabase/migrations/20261212180220_group_live_speakers.sql"),"utf8");
  assert.match(migration,/v_active_count\s*>=\s*8/);
  assert.match(migration,/for update/i);
});

async function listen(server) {
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  return `http://127.0.0.1:${server.address().port}`;
}

async function close(server) {
  if (!server.listening) return;
  server.close();
  await once(server, "close");
}

function sampleQuestions(count = 30) {
  return Array.from({ length: count }, (_, index) => ({
    q: `¿Cuál es la respuesta correcta a la pregunta única número ${index + 1}?`,
    a: [`Correcta ${index + 1}`, `Incorrecta A ${index + 1}`, `Incorrecta B ${index + 1}`, `Incorrecta C ${index + 1}`],
    correct: 0
  }));
}

async function readBody(request) {
  let body = "";
  for await (const chunk of request) body += chunk;
  return body ? JSON.parse(body) : null;
}

function supabaseMockServer(provider) {
  provider = provider || {};
  provider.liveStreams = provider.liveStreams || [];
  provider.liveChat = provider.liveChat || [];
  provider.liveParticipants = provider.liveParticipants || [];
  provider.extraMembers = provider.extraMembers || [];
  const savedQuizzes = [];
  const uploads = [];
  const pushSubscriptions = [];
  const savedMessages = [];
  const server = http.createServer(async (request, response) => {
    const url = new URL(request.url, "http://localhost");
    if (url.pathname === "/auth/v1/user") {
      if (request.headers.authorization === "Bearer valid-session-token-long") {
        response.writeHead(200, {"Content-Type":"application/json"});
        response.end(JSON.stringify({
          id:USER_ID,aud:"authenticated",role:"authenticated",
          email_confirmed_at:"2026-01-01T00:00:00Z",email:"private@example.invalid"
        }));
      } else if (request.headers.authorization === "Bearer unverified-session-token") {
        response.writeHead(200, {"Content-Type":"application/json"});
        response.end(JSON.stringify({
          id:USER_ID,aud:"authenticated",role:"authenticated",
          email:"private@example.invalid"
        }));
      } else if (request.headers.authorization === "Bearer other-valid-session-token-long") {
        response.writeHead(200, {"Content-Type":"application/json"});
        response.end(JSON.stringify({
          id:OTHER_USER_ID,aud:"authenticated",role:"authenticated",
          email_confirmed_at:"2026-01-01T00:00:00Z",email:"other@example.invalid"
        }));
      } else if (request.headers.authorization === "Bearer unrelated-valid-session-token-long") {
        response.writeHead(200, {"Content-Type":"application/json"});
        response.end(JSON.stringify({
          id:UNRELATED_USER_ID,aud:"authenticated",role:"authenticated",
          email_confirmed_at:"2026-01-01T00:00:00Z",email:"unrelated@example.invalid"
        }));
      } else if (request.headers.authorization === "Bearer phone-only-session-token") {
        response.writeHead(200, {"Content-Type":"application/json"});
        response.end(JSON.stringify({
          id:USER_ID,aud:"authenticated",role:"authenticated",
          phone_confirmed_at:"2026-01-01T00:00:00Z",phone:"+15555550123"
        }));
      } else {
        response.writeHead(401);
        response.end();
      }
      return;
    }
    if (url.pathname === "/rest/v1/rpc/is_group_owner" && request.method === "POST") {
      const body=await readBody(request);
      response.writeHead(200, {"Content-Type":"application/json"});
      response.end(JSON.stringify(
        request.headers.authorization==="Bearer valid-session-token-long"&&body.p_group_id===GROUP_ID
      ));
      return;
    }
    if (url.pathname === "/rest/v1/group_memberships") {
      const requestedUser=url.searchParams.get("user_id")?.replace(/^eq\./,"");
      const requestedGroup=url.searchParams.get("group_id")?.replace(/^eq\./,"");
      const members=[USER_ID,...(provider?.otherUserIsMember===true?[OTHER_USER_ID]:[]),...(provider.extraMembers||[])];
      const memberRows=members.map(user_id=>({group_id:GROUP_ID,user_id}));
      const result=memberRows.filter(row=>(!requestedUser||row.user_id===requestedUser)&&(!requestedGroup||requestedGroup===GROUP_ID));
      response.writeHead(200, {"Content-Type":"application/json"});
      response.end(JSON.stringify(result));
      return;
    }
    if (url.pathname === "/rest/v1/profiles" && request.method === "GET") {
      const selector=url.searchParams.get("user_id")||"";
      const ids=selector.startsWith("eq.")?[selector.slice(3)]:selector.startsWith("in.(")?selector.slice(4,-1).split(","):[];
      const rows=ids.map(user_id=>({user_id,username:user_id===USER_ID?"Anfitrión":user_id===OTHER_USER_ID?"Invitado":"Miembro de grupo"}));
      response.writeHead(200, {"Content-Type":"application/json"});
      response.end(JSON.stringify(rows));
      return;
    }
    if (url.pathname === "/rest/v1/rpc/expire_stale_group_live_streams" && request.method === "POST") {
      response.writeHead(200, {"Content-Type":"application/json"});
      response.end("0");
      return;
    }
    if (url.pathname === "/rest/v1/rpc/list_my_group_live_streams" && request.method === "POST") {
      const actor=request.headers.authorization==="Bearer other-valid-session-token-long"?OTHER_USER_ID:USER_ID;
      const memberIds=[USER_ID,...(provider?.otherUserIsMember===true?[OTHER_USER_ID]:[]),...(provider.extraMembers||[])];
      const rows=provider.liveStreams.filter(stream=>stream.status==="live"&&memberIds.includes(actor)&&stream.group_id===GROUP_ID)
        .map(stream=>({...stream,participant_status:provider.liveParticipants.find(item=>item.stream_id===stream.id&&item.user_id===actor)?.status||"viewer"}));
      response.writeHead(200, {"Content-Type":"application/json"});
      response.end(JSON.stringify(rows));
      return;
    }
    if (url.pathname === "/rest/v1/rpc/list_group_live_participants" && request.method === "POST") {
      const body=await readBody(request);
      const stream=provider.liveStreams.find(row=>row.id===body.p_stream_id);
      const rows=stream?[{user_id:stream.host_id,username:"Anfitrión",status:"accepted",is_host:true},
        ...provider.liveParticipants.filter(row=>row.stream_id===body.p_stream_id&&["pending","invited","accepted"].includes(row.status))
          .map(row=>({...row,username:row.username||"Miembro",is_host:false}))]:[];
      response.writeHead(200, {"Content-Type":"application/json"});
      response.end(JSON.stringify(rows));
      return;
    }
    if (url.pathname === "/rest/v1/rpc/manage_group_live_participant" && request.method === "POST") {
      const body=await readBody(request);
      const actor=request.headers.authorization==="Bearer other-valid-session-token-long"?OTHER_USER_ID:
        request.headers.authorization==="Bearer unrelated-valid-session-token-long"?UNRELATED_USER_ID:USER_ID;
      const stream=provider.liveStreams.find(row=>row.id===body.p_stream_id);
      const memberIds=[USER_ID,...(provider?.otherUserIsMember===true?[OTHER_USER_ID]:[]),...(provider.extraMembers||[])];
      let result={ok:false,status:403,error:"Solo miembros del grupo pueden participar."};
      if(stream&&stream.group_id===GROUP_ID&&memberIds.includes(actor)) {
        const target=["request","accept","decline","leave"].includes(body.p_action)?actor:body.p_target_user_id;
        const existing=provider.liveParticipants.find(item=>item.stream_id===body.p_stream_id&&item.user_id===target);
        const activeCount=provider.liveParticipants.filter(item=>item.stream_id===body.p_stream_id&&["invited","accepted"].includes(item.status)).length;
        if(["invite","approve","reject"].includes(body.p_action)&&actor!==stream.host_id) {
          result={ok:false,status:403,error:"Solo el anfitrión puede gestionar las invitaciones."};
        } else if(body.p_action==="invite"&&!memberIds.includes(target)) {
          result={ok:false,status:403,error:"Solo puedes invitar a miembros de este grupo."};
        } else if(body.p_action==="invite"&&activeCount>=8&&!["invited","accepted"].includes(existing?.status)) {
          result={ok:false,status:409,error:"El escenario ya tiene sus ocho plazas de invitado ocupadas o reservadas."};
        } else if(body.p_action==="approve"&&activeCount>=8) {
          result={ok:false,status:409,error:"El escenario ya tiene sus ocho plazas ocupadas o reservadas."};
        } else {
          const states={request:"pending",invite:"invited",approve:"accepted",reject:"rejected",accept:"accepted",decline:"declined",leave:"left"};
          const status=states[body.p_action];
          if(status) {
            let item=existing;
            if(!item) { item={stream_id:body.p_stream_id,user_id:target,username:target===OTHER_USER_ID?"Invitado":"Miembro de grupo"};provider.liveParticipants.push(item); }
            item.status=status;
            result={ok:true,participant:{user_id:target,username:item.username,status,is_host:false}};
          } else result={ok:false,status:400,error:"Acción no válida."};
        }
      }
      response.writeHead(200, {"Content-Type":"application/json"});
      response.end(JSON.stringify(result));
      return;
    }
    if (url.pathname === "/rest/v1/group_live_streams") {
      if (request.method === "GET") {
        const id=url.searchParams.get("id")?.replace(/^eq\./,"");
        const group=url.searchParams.get("group_id")?.replace(/^eq\./,"");
        const status=url.searchParams.get("status")?.replace(/^eq\./,"");
        const rows=(provider?.liveStreams||[]).filter(row=>
          (!id||row.id===id) && (!group||row.group_id===group) && (!status||row.status===status)
        );
        response.writeHead(200, {"Content-Type":"application/json"});
        response.end(JSON.stringify(rows));
        return;
      }
      if (request.method === "POST") {
        const body=await readBody(request);
        const row={
          id:LIVE_STREAM_ID,started_at:new Date().toISOString(),ended_at:null,
          ...body
        };
        provider.liveStreams.push(row);
        response.writeHead(201, {"Content-Type":"application/json"});
        response.end(JSON.stringify([row]));
        return;
      }
      if (request.method === "PATCH") {
        const id=url.searchParams.get("id")?.replace(/^eq\./,"");
        const row=provider.liveStreams.find(item=>item.id===id);
        if (row) Object.assign(row,await readBody(request));
        response.writeHead(204);
        response.end();
        return;
      }
    }
    if (url.pathname === "/rest/v1/group_live_chat" && request.method === "POST") {
      const body=await readBody(request);
      const row={id:"add39c5e-2b9c-4c1f-99b7-b401be112a21",created_at:new Date().toISOString(),username:body.author_id===USER_ID?"Usuario":"Miembro",...body};
      provider.liveChat.push(row);
      response.writeHead(201, {"Content-Type":"application/json"});
      response.end(JSON.stringify([row]));
      return;
    }
    if (url.pathname === "/rest/v1/rpc/read_group_live_chat" && request.method === "POST") {
      const body=await readBody(request);
      const rows=provider.liveChat.filter(row=>row.stream_id===body.p_stream_id).slice(-60);
      response.writeHead(200, {"Content-Type":"application/json"});
      response.end(JSON.stringify(rows));
      return;
    }
    if (url.pathname === "/rest/v1/push_subscriptions" && request.method === "POST") {
      pushSubscriptions.push(await readBody(request));
      response.writeHead(201, {"Content-Type":"application/json"});
      response.end("{}");
      return;
    }
    if (url.pathname === "/rest/v1/push_subscriptions" && request.method === "DELETE") {
      const endpoint = url.searchParams.get("endpoint")?.replace(/^eq\./, "");
      const userId = url.searchParams.get("user_id")?.replace(/^eq\./, "");
      const index = pushSubscriptions.findIndex(item => item.endpoint === endpoint && item.user_id === userId);
      if (index >= 0) pushSubscriptions.splice(index, 1);
      response.writeHead(204);
      response.end();
      return;
    }
    if (url.pathname === "/rest/v1/group_messages" && request.method === "POST") {
      savedMessages.push(await readBody(request));
      response.writeHead(201, {"Content-Type":"application/json"});
      response.end(JSON.stringify([{id:"bc702bcb-405d-4c43-9c93-586a7fa0dd81"}]));
      return;
    }
    if (url.pathname === "/rest/v1/rpc/list_group_quiz_question_history" && request.method === "POST") {
      await readBody(request);
      response.writeHead(200, {"Content-Type":"application/json"});
      response.end(JSON.stringify(provider?.history || []));
      return;
    }
    if (url.pathname === "/rest/v1/rpc/save_group_quiz" && request.method === "POST") {
      savedQuizzes.push(await readBody(request));
      response.writeHead(204);
      response.end();
      return;
    }
    if (url.pathname.startsWith("/storage/v1/object/avatars/") && request.method === "POST") {
      const chunks=[];
      for await (const chunk of request) chunks.push(chunk);
      uploads.push({path:url.pathname,headers:request.headers,bytes:Buffer.concat(chunks)});
      response.writeHead(200, {"Content-Type":"application/json"});
      response.end("{}");
      return;
    }
    if (url.pathname.startsWith("/storage/v1/object/group-media/") && request.method === "POST") {
      const chunks=[];
      for await (const chunk of request) chunks.push(chunk);
      uploads.push({path:url.pathname,headers:request.headers,bytes:Buffer.concat(chunks)});
      response.writeHead(200, {"Content-Type":"application/json"});
      response.end("{}");
      return;
    }
    if (url.pathname.startsWith("/storage/v1/object/sign/group-media/") && request.method === "POST") {
      response.writeHead(200, {"Content-Type":"application/json"});
      response.end(JSON.stringify({signedURL:`/object/sign/group-media/${GROUP_ID}/asset.png?token=short`}));
      return;
    }
    // Mirror the production Gemini generateContent REST contract.
    if (provider && url.pathname === "/v1beta/models/gemini-3.8-flash:generateContent" && request.method === "POST") {
      const body=await readBody(request);
      provider.requests.push({headers:request.headers,body});
      response.writeHead(200, {"Content-Type":"application/json"});
      const generatedQuestions=Array.isArray(provider.questionsByAttempt)&&provider.questionsByAttempt.length
        ?provider.questionsByAttempt.shift():provider.questions;
      response.end(JSON.stringify({candidates:[{content:{parts:[{text:JSON.stringify({questions:generatedQuestions})}]},finishReason:"STOP"}]}));
      return;
    }
    response.writeHead(404);
    response.end();
  });
  return {server,savedQuizzes,uploads,pushSubscriptions,savedMessages};
}

function apiHeaders(appUrl, token) {
  return {
    "Content-Type":"application/json",
    Origin:appUrl,
    ...(token ? {Authorization:`Bearer ${token}`} : {})
  };
}

test("LAN app origins are limited to the local interface and use its Supabase address", () => {
  const request = {
    headers: {
      origin: "http://192.168.1.24:3000",
      host: "192.168.1.24:3000"
    },
    socket: { localAddress: "192.168.1.24" }
  };
  assert.doesNotThrow(() => assertSameOrigin(request));
  assert.equal(
    supabaseUrlForRequest("http://127.0.0.1:54321", request),
    "http://192.168.1.24:54321"
  );

  assert.throws(() => assertSameOrigin({
    ...request,
    headers: { ...request.headers, origin: "http://192.168.1.24:54322" }
  }), /Origen no permitido/);
  assert.throws(() => assertSameOrigin({
    ...request,
    socket: { localAddress: "192.168.1.25" }
  }), /Origen no permitido/);
});

test("local APIs reject unconfigured, anonymous, invalid, unverified, phone-only, and cross-origin sessions", async t => {
  const supabase = supabaseMockServer();
  const supabaseUrl = await listen(supabase.server);
  const app = await createServer({supabaseUrl,supabaseAnonKey:"mock-public-anon-key"});
  const appUrl = await listen(app);
  const unconfigured = await createServer({supabaseUrl:"",supabaseAnonKey:""});
  const unconfiguredUrl = await listen(unconfigured);
  t.after(async () => {
    await close(app);
    await close(unconfigured);
    await close(supabase.server);
  });

  const noConfig = await fetch(`${unconfiguredUrl}/api/generate-test`, {
    method:"POST",headers:apiHeaders(unconfiguredUrl,"valid-session-token-long"),
    body:JSON.stringify({groupId:GROUP_ID,category:"Ciencia",topic:"Astronomía",reference:""})
  });
  assert.equal(noConfig.status,503);
  const unconfiguredPage=await fetch(`${unconfiguredUrl}/`);
  assert.equal(unconfiguredPage.status,200);
  assert.doesNotMatch(
    unconfiguredPage.headers.get("content-security-policy"),
    /(?:img-src|media-src|connect-src)[^;]*'none'/
  );
  assert.match(await unconfiguredPage.text(),/typeof false !== "undefined" && false === true/);

  const requests = [
    {headers:apiHeaders(appUrl), expected:401},
    {headers:apiHeaders(appUrl,"invalid-token-value"), expected:401},
    {headers:apiHeaders(appUrl,"unverified-session-token"), expected:401},
    {headers:apiHeaders(appUrl,"phone-only-session-token"), expected:401},
    {headers:{...apiHeaders(appUrl,"valid-session-token-long"),Origin:"https://attacker.example"},expected:403}
  ];
  for (const request of requests) {
    const response=await fetch(`${appUrl}/api/custom-tests`,{
      method:"POST",headers:request.headers,body:JSON.stringify({groupId:GROUP_ID,questions:sampleQuestions(5)})
    });
    assert.equal(response.status,request.expected);
  }
  const unknown=await fetch(`${appUrl}/api/not-a-route`,{
    method:"GET",headers:apiHeaders(appUrl)
  });
  assert.equal(unknown.status,401);
});

test("interface translation uses the configured provider without requiring a user session", async t => {
  const providerRequests=[];
  const app=await createServer({
    googleTranslateApiKey:"server-only-mock-key",
    translationFetch:async(url,options)=>{
      providerRequests.push({url,options});
      const body=JSON.parse(options.body);
      return {
        ok:true,
        json:async()=>({data:{translations:body.q.map(text=>({translatedText:`translated:${text}`}))}})
      };
    }
  });
  const appUrl=await listen(app);
  const unconfigured=await createServer({googleTranslateApiKey:""});
  const unconfiguredUrl=await listen(unconfigured);
  t.after(async()=>{await close(app);await close(unconfigured);});

  const request=()=>fetch(`${appUrl}/api/translate`,{
    method:"POST",
    headers:apiHeaders(appUrl),
    body:JSON.stringify({target:"fr",texts:["Grupos","Mis chats"]})
  });
  const response=await request();
  assert.equal(response.status,200);
  assert.deepEqual((await response.json()).translations,["translated:Grupos","translated:Mis chats"]);
  assert.equal(providerRequests.length,1);
  assert.equal(new URL(providerRequests[0].url).searchParams.get("key"),"server-only-mock-key");
  assert.deepEqual(JSON.parse(providerRequests[0].options.body),{
    q:["Grupos","Mis chats"],source:"es",target:"fr",format:"text"
  });

  const cached=await request();
  assert.equal(cached.status,200);
  assert.equal(providerRequests.length,1);

  const invalid=await fetch(`${appUrl}/api/translate`,{
    method:"POST",headers:apiHeaders(appUrl),body:JSON.stringify({target:"fr",texts:[""]})
  });
  assert.equal(invalid.status,400);
  const crossOrigin=await fetch(`${appUrl}/api/translate`,{
    method:"POST",
    headers:{...apiHeaders(appUrl),Origin:"https://attacker.example"},
    body:JSON.stringify({target:"fr",texts:["Grupos"]})
  });
  assert.equal(crossOrigin.status,403);

  const missingKey=await fetch(`${unconfiguredUrl}/api/translate`,{
    method:"POST",
    headers:apiHeaders(unconfiguredUrl),
    body:JSON.stringify({target:"en",texts:["Grupos"]})
  });
  assert.equal(missingKey.status,503);
});

test("custom test API authorizes the Supabase owner, saves keys through an RPC, and omits keys publicly", async t => {
  const supabase=supabaseMockServer();
  const supabaseUrl=await listen(supabase.server);
  const app=await createServer({supabaseUrl,supabaseAnonKey:"mock-public-anon-key"});
  const appUrl=await listen(app);
  t.after(async()=>{await close(app);await close(supabase.server);});

  const questions=sampleQuestions(5);
  const denied=await fetch(`${appUrl}/api/custom-tests`,{
    method:"POST",headers:apiHeaders(appUrl,"valid-session-token-long"),
    body:JSON.stringify({groupId:OTHER_USER_ID,questions})
  });
  assert.equal(denied.status,403);
  assert.equal(supabase.savedQuizzes.length,0);

  const response=await fetch(`${appUrl}/api/custom-tests`,{
    method:"POST",headers:apiHeaders(appUrl,"valid-session-token-long"),
    body:JSON.stringify({groupId:GROUP_ID,questions})
  });
  assert.equal(response.status,201);
  const result=await response.json();
  assert.equal(result.groupId,GROUP_ID);
  assert.equal(result.questions.length,5);
  assert.equal(Object.hasOwn(result.questions[0],"correct"),false);
  assert.doesNotMatch(JSON.stringify(result),/"correct"\s*:/);
  assert.equal(supabase.savedQuizzes.length,1);
  assert.equal(supabase.savedQuizzes[0].p_questions[0].correct_index,0);
  assert.equal(supabase.savedQuizzes[0].p_group_id,GROUP_ID);

  const wrongOwner=await fetch(`${appUrl}/api/custom-tests`,{
    method:"POST",headers:apiHeaders(appUrl,"valid-session-token-long"),
    body:JSON.stringify({groupId:"f4a6ace7-48d3-4f4e-9f44-88da917e4caa",questions})
  });
  assert.equal(wrongOwner.status,403);
});

test("push subscriptions are owner-bound, validate provider endpoints, and dispatch without message content", async t => {
  const supabase=supabaseMockServer();
  const supabaseUrl=await listen(supabase.server);
  const dispatchRequests=[];
  let dispatchResult={sent:1,failed:0};
  const dispatchSecret="a-private-dispatch-secret-with-more-than-32-bytes";
  const vapidPublicKey="A".repeat(87);
  const app=await createServer({
    supabaseUrl,
    supabaseAnonKey:"mock-public-anon-key",
    pushVapidPublicKey:vapidPublicKey,
    pushDispatchSecret:dispatchSecret,
    pushFetch:async(url,options)=>{
      dispatchRequests.push({url,options,body:JSON.parse(options.body)});
      return new Response(JSON.stringify(dispatchResult),{status:200});
    }
  });
  const appUrl=await listen(app);
  t.after(async()=>{await close(app);await close(supabase.server);});

  const liveStreams=await fetch(`${appUrl}/api/live-streams/active`,{
    method:"POST",headers:apiHeaders(appUrl,"valid-session-token-long"),body:"{}"
  });
  assert.equal(liveStreams.status,200);
  assert.deepEqual(await liveStreams.json(),[]);

  const config=await fetch(`${appUrl}/api/push/config`,{
    method:"POST",headers:apiHeaders(appUrl),body:"{}"
  });
  assert.equal(config.status,200);
  assert.deepEqual(await config.json(),{enabled:true,publicKey:vapidPublicKey});
  const crossOriginConfig=await fetch(`${appUrl}/api/push/config`,{
    method:"POST",
    headers:{...apiHeaders(appUrl),Origin:"https://attacker.example"},
    body:"{}"
  });
  assert.equal(crossOriginConfig.status,403);

  const endpoint="https://fcm.googleapis.com/fcm/send/subscriber-token";
  const subscription={
    endpoint,
    keys:{
      p256dh:Buffer.alloc(65,1).toString("base64url"),
      auth:Buffer.alloc(16,2).toString("base64url")
    }
  };
  const anonymous=await fetch(`${appUrl}/api/push/subscribe`,{
    method:"POST",headers:apiHeaders(appUrl),body:JSON.stringify(subscription)
  });
  assert.equal(anonymous.status,401);
  const invalid=await fetch(`${appUrl}/api/push/subscribe`,{
    method:"POST",
    headers:apiHeaders(appUrl,"valid-session-token-long"),
    body:JSON.stringify({...subscription,endpoint:"https://127.0.0.1/admin"})
  });
  assert.equal(invalid.status,400);
  assert.equal(supabase.pushSubscriptions.length,0);

  const subscribed=await fetch(`${appUrl}/api/push/subscribe`,{
    method:"POST",
    headers:apiHeaders(appUrl,"valid-session-token-long"),
    body:JSON.stringify(subscription)
  });
  assert.equal(subscribed.status,201);
  assert.deepEqual(supabase.pushSubscriptions[0],{
    user_id:USER_ID,
    endpoint,
    p256dh:subscription.keys.p256dh,
    auth:subscription.keys.auth
  });
  assert.equal(supabase.pushSubscriptions.length,1);

  const message=await fetch(`${appUrl}/api/group-message`,{
    method:"POST",
    headers:apiHeaders(appUrl,"valid-session-token-long"),
    body:JSON.stringify({groupId:GROUP_ID,type:"text",payload:{text:"mensaje privado"}})
  });
  assert.equal(message.status,201);
  const saved=await message.json();
  assert.equal(saved.id,"bc702bcb-405d-4c43-9c93-586a7fa0dd81");
  assert.equal(saved.notificationWarning,undefined);
  assert.equal(dispatchRequests.length,1);
  assert.equal(dispatchRequests[0].url,`${supabaseUrl}/functions/v1/dispatch-group-push`);
  assert.equal(dispatchRequests[0].options.headers.Authorization,`Bearer ${dispatchSecret}`);
  assert.deepEqual(dispatchRequests[0].body,{groupId:GROUP_ID,authorId:USER_ID});
  assert.doesNotMatch(JSON.stringify(dispatchRequests[0].body),/mensaje privado/);

  dispatchResult={sent:0,failed:1};
  const partial=await fetch(`${appUrl}/api/group-message`,{
    method:"POST",
    headers:apiHeaders(appUrl,"valid-session-token-long"),
    body:JSON.stringify({groupId:GROUP_ID,type:"text",payload:{text:"otro mensaje"}})
  });
  assert.equal(partial.status,201);
  assert.match((await partial.json()).notificationWarning,/algunas notificaciones/);

  const removed=await fetch(`${appUrl}/api/push/unsubscribe`,{
    method:"POST",
    headers:apiHeaders(appUrl,"valid-session-token-long"),
    body:JSON.stringify({endpoint})
  });
  assert.equal(removed.status,200);
  assert.equal(supabase.pushSubscriptions.length,0);

  const page=await fetch(`${appUrl}/`);
  assert.doesNotMatch(await page.text(),new RegExp(dispatchSecret));
});

test("push APIs report missing configuration and expose installable PWA assets", async t => {
  const supabase=supabaseMockServer();
  const supabaseUrl=await listen(supabase.server);
  const app=await createServer({supabaseUrl,supabaseAnonKey:"mock-public-anon-key"});
  const appUrl=await listen(app);
  t.after(async()=>{await close(app);await close(supabase.server);});

  const config=await fetch(`${appUrl}/api/push/config`,{
    method:"POST",headers:apiHeaders(appUrl),body:"{}"
  });
  assert.equal(config.status,200);
  assert.deepEqual(await config.json(),{enabled:false,publicKey:""});

  const subscription=await fetch(`${appUrl}/api/push/subscribe`,{
    method:"POST",
    headers:apiHeaders(appUrl,"valid-session-token-long"),
    body:JSON.stringify({endpoint:"https://fcm.googleapis.com/fcm/send/abc",keys:{p256dh:"A".repeat(87),auth:"A".repeat(22)}})
  });
  assert.equal(subscription.status,503);

  const manifest=await fetch(`${appUrl}/manifest.webmanifest`);
  assert.equal(manifest.status,200);
  assert.match(manifest.headers.get("content-type"),/application\/manifest\+json/);
  assert.equal((await manifest.json()).display,"standalone");
  const worker=await fetch(`${appUrl}/service-worker.js`);
  assert.equal(worker.status,200);
  assert.match(worker.headers.get("service-worker-allowed"),/^\//);
  assert.match(await worker.text(),/addEventListener\("push"/);
});

test("avatar upload requires an authenticated same-origin user and enforces MIME and size", async t => {
  const supabase=supabaseMockServer();
  const supabaseUrl=await listen(supabase.server);
  const app=await createServer({supabaseUrl,supabaseAnonKey:"mock-public-anon-key"});
  const appUrl=await listen(app);
  t.after(async()=>{await close(app);await close(supabase.server);});

  const png=Buffer.from([0x89,0x50,0x4e,0x47,0x0d,0x0a,0x1a,0x0a]);
  const response=await fetch(`${appUrl}/api/avatar-upload`,{
    method:"POST",headers:apiHeaders(appUrl,"valid-session-token-long"),
    body:JSON.stringify({mime:"image/png",data:png.toString("base64")})
  });
  assert.equal(response.status,201);
  const result=await response.json();
  assert.match(result.avatarKey,/^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}\.png$/);
  assert.equal(supabase.uploads.length,1);
  assert.equal(supabase.uploads[0].headers.authorization,"Bearer valid-session-token-long");
  assert.match(supabase.uploads[0].path,/\/storage\/v1\/object\/avatars\/[a-f0-9-]+\.png$/);

  const spoofed=await fetch(`${appUrl}/api/avatar-upload`,{
    method:"POST",headers:apiHeaders(appUrl,"valid-session-token-long"),
    body:JSON.stringify({mime:"image/png",data:Buffer.from("not a png").toString("base64")})
  });
  assert.equal(spoofed.status,400);
  assert.equal(supabase.uploads.length,1);
});

test("AI questions are stored in Supabase and never expose answer keys", async t => {
  const previousQuestion=sampleQuestions(1)[0].q;
  const freshQuestions=sampleQuestions().map((question,index)=>({...question,q:`Pregunta inédita número ${index+1} sobre un conocimiento distinto?`}));
  const provider={requests:[],questions:sampleQuestions(),questionsByAttempt:[sampleQuestions(),freshQuestions],history:[previousQuestion]};
  const supabase=supabaseMockServer(provider);
  const supabaseUrl=await listen(supabase.server);
  const app=await createServer({
    supabaseUrl,supabaseAnonKey:"mock-public-anon-key",
    geminiApiKey:"mock-gemini-key",
    geminiModel:"gemini-3.8-flash",
    geminiApiBaseUrl:`${supabaseUrl}/v1beta`
  });

  const appUrl=await listen(app);
  t.after(async()=>{await close(app);await close(supabase.server);});

  const response=await fetch(`${appUrl}/api/generate-test`,{
    method:"POST",headers:apiHeaders(appUrl,"valid-session-token-long"),
    body:JSON.stringify({
      groupId:GROUP_ID,category:"Ciencia",topic:"Botánica",
      reference:"Las plantas realizan la fotosíntesis."
    })
  });
  assert.equal(response.status,201);
  const result=await response.json();
  assert.equal(result.questions.length,30);
  assert.equal(provider.requests.length,2,"Gemini debe regenerar el test si devuelve una pregunta histórica");
  assert.equal(Object.hasOwn(result.questions[0],"correct"),false);
  assert.equal(supabase.savedQuizzes[0].p_questions[0].correct_index,0);
  assert.equal(provider.requests[0].headers["x-goog-api-key"],"mock-gemini-key");
  assert.match(provider.requests[0].body.contents[0].parts[0].text,/Botánica/);
  assert.match(provider.requests[0].body.contents[0].parts[0].text,/PREGUNTAS YA UTILIZADAS/);
  assert.match(provider.requests[0].body.contents[0].parts[0].text,/transformar la energía luminosa/);
  assert.equal(JSON.stringify(result).includes("mock-gemini-key"),false);
});

test("HTML has local Supabase config, no CDN Supabase SDK, and schema protects contact and member data", async t => {
  const supabase=supabaseMockServer();
  const supabaseUrl=await listen(supabase.server);
  const app=await createServer({
    supabaseUrl,supabaseAnonKey:"mock-public-anon-key"
  });
  const appUrl=await listen(app);
  t.after(async()=>{await close(app);await close(supabase.server);});

  const page=await fetch(`${appUrl}/`);
  assert.equal(page.status,200);
  const html=await page.text();
  const authErrorFunction=html.match(/function accountAuthErrorMessage\(error\) \{[\s\S]*?(?=\n    async function supabaseRest)/)?.[0];
  assert.ok(authErrorFunction);
  const authErrorContext={};
  vm.runInNewContext(
    `${authErrorFunction}; this.accountAuthErrorMessage=accountAuthErrorMessage;`,
    authErrorContext
  );
  assert.match(
    authErrorContext.accountAuthErrorMessage({code:"email_exists"}),
    /^Ya existe una cuenta con ese correo\. Inicia sesión en lugar de crear otra\. \[código email_exists\]$/
  );
  assert.match(
    authErrorContext.accountAuthErrorMessage({status:422,code:"unexpected_auth_code"}),
    /HTTP 422 · código unexpected_auth_code/
  );
  assert.match(
    authErrorContext.accountAuthErrorMessage({status:502,code:"smtp_rejected",serverMessage:"SMTP authentication failed"}),
    /SMTP authentication failed/
  );
  assert.match(html,/mock-public-anon-key/);
  assert.doesNotMatch(html,/cdn\.jsdelivr\.net\/npm\/@supabase|createClient/);
  assert.match(html,/const APP_SETTINGS_KEY = "pertineo\.preferences"/);
  assert.match(html,/localStorage\.getItem\(APP_SETTINGS_KEY\)/);
  assert.match(html,/id="settings-profile-visibility"/);
  assert.doesNotMatch(html,/sidebar-note|Tu conocimiento te conecta|cada interés compartido/);
  assert.match(html,/id="settings-auto-download"/);
  assert.match(html,/id="settings-theme"/);
  assert.match(html,/id="settings-chat-font-size"/);
  assert.match(html,/manifest\.webmanifest/);
  assert.match(html,/firebase-client\.js/);
  assert.match(html,/id="pertineo-splash"/);
  assert.match(html,/Amsoulioff/);
  assert.doesNotMatch(html,/Alex López|@alexexplora/);
  assert.match(html,/<strong>Perfil<\/strong><span>Inicia sesión<\/span>/);
  assert.match(html,/background:\s*#1d211e/);
  assert.match(html,/\[hidden\]\s*\{\s*display:none !important;/);
  assert.doesNotMatch(html,/profile-(?:group|chat|status)-count|class="profile-stats"/);
  assert.match(html,/--canvas:#F0F2F5/);
  assert.match(html,/--whatsapp-gradient:linear-gradient\(135deg,#B9E000/);
  const firebaseResponse=await fetch(`${appUrl}/firebase-client.js`);
  assert.equal(firebaseResponse.status,200);
  assert.match(firebaseResponse.headers.get("content-type"),/application\/javascript/);
  const nativeAuthResponse=await fetch(`${appUrl}/native-auth.js`);
  assert.equal(nativeAuthResponse.status,200);
  assert.match(nativeAuthResponse.headers.get("content-type"),/application\/javascript/);
  const accountForm=html.match(/<form class="modal" id="account-form">[\s\S]*?<\/form>/)?.[0];
  assert.ok(accountForm);
  assert.match(accountForm,/type="email"/);
  assert.match(accountForm,/id="google-sign-in"/);
  assert.match(accountForm,/id="send-login-code"/);
  assert.match(html,/function getAuthRedirectTo\(\)/);
  assert.match(html,/async function handleNativeAuthCallback\(callbackUrl\)/);
  assert.match(html,/otp\?redirect_to=/);
  assert.match(html,/create_user:false/);
  assert.match(html,/const repeatedSignup=/);
  assert.doesNotMatch(accountForm,/phone|SMS|tel[eé]fono/i);
  assert.match(page.headers.get("content-security-policy")||"",/firebaseinstallations\.googleapis\.com/);
  assert.match(page.headers.get("content-security-policy")||"",/https:\/\/\*\.google-analytics\.com/);
  assert.match(await firebaseResponse.text(),/pertineo-servis/);
  assert.doesNotMatch(html,/localStorage\.(?:getItem|setItem)\(["']pertineo\.(?:groups|memberships|account|auth|tokens|profile)["']/);
  assert.equal((await fetch(`${appUrl}/server.js`)).status,404);
  assert.equal((await fetch(`${appUrl}/sample-quiz-bank.json`)).status,404);

  const schema=await fs.readFile(path.join(__dirname,"supabase-schema.sql"),"utf8");
  assert.match(schema,/profile owner reads own row[\s\S]*?for select to authenticated using \(\(select auth\.uid\(\)\) = user_id\)/);
  assert.match(schema,/profile_visibility text not null default 'public' check \(profile_visibility in \('public', 'members', 'private'\)\)/i);
  assert.match(schema,/app_preferences jsonb not null default '\{\}'::jsonb check \(jsonb_typeof\(app_preferences\) = 'object'\)/i);
  const publicView=schema.match(/create view public\.public_profiles as[\s\S]*?;/i);
  assert.ok(publicView);
  const projection=publicView[0].match(/select([\s\S]*?)from public\.profiles/i);
  assert.ok(projection);
  assert.match(projection[1],/p\.username,\s*p\.avatar_key/i);
  assert.doesNotMatch(projection[1],/user_id|email|phone/i);
  assert.match(publicView[0],/p\.profile_visibility = 'public'/i);
  assert.match(publicView[0],/p\.profile_visibility = 'members'[\s\S]*?group_memberships[\s\S]*?viewer_membership\.user_id = auth\.uid\(\)/i);
  assert.match(schema,/create policy "members send group messages"[\s\S]*?author_id = \(select auth\.uid\(\)\)/);
  assert.match(schema,/create policy "members publish group statuses"[\s\S]*?author_id = \(select auth\.uid\(\)\)/);
  assert.match(schema,/grant execute on function public\.grade_group_quiz\(uuid, jsonb\) to authenticated/i);
  assert.match(schema,/grant execute on function public\.is_group_owner\(uuid\) to authenticated/i);
  assert.match(schema,/create table if not exists public\.push_subscriptions[\s\S]*?enable row level security/i);
  assert.match(schema,/create policy "users manage own push subscriptions"[\s\S]*?auth\.uid\(\)\) = user_id/i);
  assert.match(schema,/attempt_count >= 3/);
  assert.doesNotMatch(schema,/grant select[^;]*quiz_answer_keys/i);
  assert.match(schema,/file_size_limit, allowed_mime_types/);
});

test("Supabase config is injected into the page, but no service-role value is available", async t => {
  const app=await createServer({
    supabaseUrl:"https://example.supabase.co",
    supabaseAnonKey:"public-anon-key",
    googleTranslateApiKey:"server-only-google-translation-key"
  });
  const appUrl=await listen(app);
  t.after(()=>close(app));
  const html=await (await fetch(`${appUrl}/`)).text();
  assert.match(html,/const SUPABASE_URL = "https:\/\/example\.supabase\.co"/);
  assert.match(html,/const SUPABASE_ANON_KEY = "public-anon-key"/);
  assert.match(html,/typeof true !== "undefined" && true === true/);
  assert.doesNotMatch(html,/service.role|service_role|SUPABASE_SERVICE/i);
  assert.doesNotMatch(html,/server-only-google-translation-key/);
});

test("email signup verification survives restart and verified sessions persist", async () => {
  const html=await fs.readFile(path.join(__dirname,"index.html"),"utf8");
  const functions=[
    html.match(/    function savePendingVerification\(identity, type="signup"\) \{[\s\S]*?\n    \}/)?.[0],
    html.match(/    function restorePendingVerification\(\) \{[\s\S]*?\n    \}/)?.[0],
    html.match(/    function setSession\(session\) \{[\s\S]*?\n    \}/)?.[0]
  ];
  assert.ok(functions.every(Boolean));

  const values=new Map();
  const storage={
    getItem:key=>values.has(key)?values.get(key):null,
    setItem:(key,value)=>values.set(key,String(value)),
    removeItem:key=>values.delete(key)
  };
  const createContext=()=>{
    const context={
      localStorage:storage,
      AUTH_PENDING_VERIFICATION_KEY:"pertineo.auth.pending-verification",
      AUTH_REFRESH_TOKEN_KEY:"pertineo.auth.refresh-token",
      verification:null,
      accessToken:null,
      refreshToken:null,
      currentAccountUser:null
    };
    vm.runInNewContext(
      `${functions.join("\n")}\nthis.auth={savePendingVerification,restorePendingVerification,setSession};`,
      context
    );
    return context;
  };

  createContext().auth.savePendingVerification("person@example.com");
  const restarted=createContext();
  const pending=restarted.auth.restorePendingVerification();
  assert.equal(pending.identity,"person@example.com");
  assert.equal(pending.type,"signup");

  const loginPendingContext=createContext();
  loginPendingContext.auth.savePendingVerification("person@example.com","email");
  const restoredLoginPending=createContext().auth.restorePendingVerification();
  assert.equal(restoredLoginPending.identity,"person@example.com");
  assert.equal(restoredLoginPending.type,"email");

  restarted.auth.setSession({
    access_token:"access-token",
    refresh_token:"refresh-token-one",
    user:{id:"user-id",email:"person@example.com"}
  });
  assert.equal(values.get("pertineo.auth.refresh-token"),"refresh-token-one");
  assert.equal(values.has("pertineo.auth.pending-verification"),false);

  restarted.auth.setSession({
    access_token:"next-access-token",
    refresh_token:"refresh-token-two",
    user:{id:"user-id",email:"person@example.com"}
  });
  assert.equal(values.get("pertineo.auth.refresh-token"),"refresh-token-two");
  restarted.auth.setSession(null);
  assert.equal(values.has("pertineo.auth.refresh-token"),false);

  assert.match(html,/savePendingVerification\(identity\)/);
  assert.match(html,/pendingVerification=restorePendingVerification\(\)/);
  const setAccountMode=html.match(/    function setAccountMode\(mode\) \{[\s\S]*?\n    \}/)?.[0];
  assert.ok(setAccountMode);
  const elements={};
  const document={
    getElementById:id=>elements[id]||(elements[id]={
      hidden:false,required:false,autocomplete:"",textContent:"",
      parentElement:{hidden:false}
    })
  };
  const modeContext={document,accountMode:"signup",verification:{identity:"person@example.com",type:"signup"}};
  vm.runInNewContext(`${setAccountMode}\nthis.setMode=setAccountMode;`,modeContext);
  modeContext.setMode("verify");
  assert.equal(elements["switch-account-mode"].hidden,false);
  assert.equal(elements["switch-account-mode"].textContent,"Ya confirmé mi correo");
  modeContext.setMode("login");
  assert.equal(elements["switch-account-mode"].textContent,"Volver a verificar correo");
  assert.equal(elements["send-login-code"].hidden,false);
  modeContext.setMode("verify");
  assert.equal(elements["send-login-code"].hidden,true);
});

test("profile chip shows the signed-in name and selected avatar", async () => {
  const html=await fs.readFile(path.join(__dirname,"index.html"),"utf8");
  const setPublicProfile=html.match(/    function setPublicProfile\(username, avatarKey\) \{[\s\S]*?\n    \}/)?.[0];
  assert.ok(setPublicProfile);
  const element=()=>({
    textContent:"",
    children:[],
    attributes:new Map(),
    setAttribute(name,value){this.attributes.set(name,value);},
    removeAttribute(name){this.attributes.delete(name);},
    replaceChildren(...children){this.children=children;}
  });
  const elements={
    ".profile-copy h2":element(),
    ".profile-copy p":element(),
    ".mini-profile-info strong":element(),
    ".mini-profile-info span":element()
  };
  const avatars=[element(),element()];
  const context={
    currentAccountUser:null,
    accessToken:null,
    profilePhotoKey:"",
    SUPABASE_URL:"https://example.supabase.co",
    currentAppLocale:()=>"es",
    document:{
      querySelector:selector=>elements[selector],
      querySelectorAll:()=>avatars,
      createElement:()=>({src:"",alt:""})
    }
  };
  vm.runInNewContext(`${setPublicProfile}\nthis.setPublicProfile=setPublicProfile;`,context);

  context.setPublicProfile("","");
  assert.equal(elements[".mini-profile-info strong"].textContent,"Perfil");
  assert.equal(elements[".mini-profile-info span"].textContent,"Inicia sesión");

  context.currentAccountUser={user_metadata:{full_name:"Ana Sol"}};
  context.accessToken="access-token";
  context.setPublicProfile("Ana Sol","123e4567-e89b-42d3-a456-426614174000.jpg");
  assert.equal(elements[".mini-profile-info strong"].textContent,"Ana Sol");
  assert.equal(elements[".mini-profile-info span"].textContent,"Sesión iniciada");
  assert.equal(elements[".profile-copy h2"].textContent,"Ana Sol");
  assert.equal(avatars.length,2);
  for (const avatar of avatars) {
    assert.match(avatar.children[0].src,/\/storage\/v1\/object\/public\/avatars\/123e4567-e89b-42d3-a456-426614174000\.jpg$/);
  }
});

test("public deploy config contains only the hosted Supabase client values", async () => {
  const renderConfig=await fs.readFile(path.join(__dirname,"render.yaml"),"utf8");
  assert.match(renderConfig,/startCommand: node server\.js/);
  assert.match(renderConfig,/key: HOST\s+value: 0\.0\.0\.0/);

  const androidBuild=await fs.readFile(path.join(__dirname,"scripts","build-android.ps1"),"utf8");
  const serverUrlPattern=androidBuild.match(/ValidatePattern\('([^']+)'\)/)?.[1];
  assert.ok(serverUrlPattern);
  assert.equal(new RegExp(serverUrlPattern).test("https://pertineo.onrender.com"),true);
  assert.equal(new RegExp(serverUrlPattern).test("http://192.168.1.50:3000"),true);
  assert.equal(new RegExp(serverUrlPattern).test("https://pertineo.onrender.com/path"),false);

  const hasRootEnv=await fs.access(path.join(__dirname,".env")).then(()=>true,()=>false);
  const desktopConfigPath=path.join(__dirname,"electron","public-config.json");
  const webEnvPath=path.join(__dirname,"dist","web",".env");
  if (!hasRootEnv) {
    assert.equal(await fs.access(desktopConfigPath).then(()=>true,()=>false),false);
    assert.equal(await fs.access(webEnvPath).then(()=>true,()=>false),false);
    return;
  }

  const publicConfig=JSON.parse(await fs.readFile(desktopConfigPath,"utf8"));
  assert.deepEqual(Object.keys(publicConfig).sort(),["SUPABASE_ANON_KEY","SUPABASE_URL"]);
  assert.match(publicConfig.SUPABASE_URL,/^https:\/\//);
  assert.doesNotMatch(publicConfig.SUPABASE_ANON_KEY,/service_role/i);
  const webEnv=await fs.readFile(webEnvPath,"utf8");
  assert.match(webEnv,/^SUPABASE_URL=/m);
  assert.match(webEnv,/^SUPABASE_ANON_KEY=/m);
  assert.doesNotMatch(webEnv,/SERVICE_ROLE|GEMINI_API_KEY|TURN_SHARED_SECRET/i);
});

test("private group media upload enforces membership, real MIME signatures, and size", async t => {
  const supabase=supabaseMockServer();
  const supabaseUrl=await listen(supabase.server);
  const app=await createServer({supabaseUrl,supabaseAnonKey:"mock-public-anon-key"});
  const appUrl=await listen(app);
  t.after(async()=>{await close(app);await close(supabase.server);});
  const headers={...apiHeaders(appUrl,"valid-session-token-long"),"x-group-id":GROUP_ID,"Content-Type":"image/png"};
  const png=Buffer.from([0x89,0x50,0x4e,0x47,0x0d,0x0a,0x1a,0x0a,1]);
  const ok=await fetch(`${appUrl}/api/group-media-upload`,{method:"POST",headers,body:png});
  assert.equal(ok.status,201);
  const uploaded=await ok.json();
  assert.match(uploaded.path,new RegExp(`^${GROUP_ID}/[a-f0-9-]+\\.png$`));
  assert.equal(uploaded.kind,"image");
  assert.equal(supabase.uploads.length,1);
  assert.equal(supabase.uploads[0].headers.authorization,"Bearer valid-session-token-long");

  const spoof=await fetch(`${appUrl}/api/group-media-upload`,{method:"POST",headers,body:Buffer.from("not png")});
  assert.equal(spoof.status,400);
  const unsupported=await fetch(`${appUrl}/api/group-media-upload`,{
    method:"POST",headers:{...headers,"Content-Type":"application/octet-stream"},body:png
  });
  assert.equal(unsupported.status,415);
  const oversized=await fetch(`${appUrl}/api/group-media-upload`,{
    method:"POST",headers,body:Buffer.alloc(20*1024*1024+1,1)
  });
  assert.equal(oversized.status,413);
  const unknown=await fetch(`${appUrl}/api/group-media-upload`,{
    method:"POST",headers:{...headers,"x-group-id":OTHER_USER_ID},body:png
  });
  assert.equal(unknown.status,403);
  assert.equal(supabase.uploads.length,1);
});

test("message types validate structured payloads and private media paths", () => {
  assert.deepEqual(validateMessagePayload("text",{text:" hola "}),{text:" hola "});
  assert.throws(()=>validateMessagePayload("music",{url:"https://media.example"}),{status:400});
  assert.throws(()=>validateMessagePayload("location",{latitude:91,longitude:0}),{status:400});
  assert.throws(()=>validateMessagePayload("contact",{username:"Ana",avatar_key:"",contact_shared:false}),{status:400});
  assert.throws(()=>validateMessagePayload("image",{
    path:`${OTHER_USER_ID}/00000000-0000-4000-8000-000000000001.png`,mime:"image/png"
  },GROUP_ID),{status:400});
  assert.doesNotThrow(()=>validateMessagePayload("image",{
    path:`${GROUP_ID}/00000000-0000-4000-8000-000000000001.png`,mime:"image/png"
  }));
});

test("status expiry helper and schema enforce a 24-hour member-only lifetime", async () => {
  const schema=await fs.readFile(path.join(__dirname,"supabase-schema.sql"),"utf8");
  assert.equal(isStatusExpired("2026-01-01T00:00:00Z",Date.parse("2026-01-01T00:00:00Z")),true);
  assert.equal(isStatusExpired("2026-01-01T00:00:01Z",Date.parse("2026-01-01T00:00:00Z")),false);
  assert.equal(isStatusExpired("invalid",Date.now()),true);
  assert.match(schema,/now\(\) \+ interval '24 hours'/i);
  assert.match(schema,/where gs\.expires_at > now\(\)/i);
  assert.match(schema,/publish_group_status/);
});

test("call signaling rejects unauthenticated group members before persistence", async t => {
  const supabase=supabaseMockServer();
  const supabaseUrl=await listen(supabase.server);
  const app=await createServer({supabaseUrl,supabaseAnonKey:"mock-public-anon-key"});
  const appUrl=await listen(app);
  t.after(async()=>{await close(app);await close(supabase.server);});
  const denied=await fetch(`${appUrl}/api/group-signaling`,{
    method:"POST",headers:apiHeaders(appUrl,"valid-session-token-long"),
    body:JSON.stringify({groupId:OTHER_USER_ID,recipientId:USER_ID,type:"offer",payload:{sdp:"offer"}})
  });
  assert.equal(denied.status,403);
});
