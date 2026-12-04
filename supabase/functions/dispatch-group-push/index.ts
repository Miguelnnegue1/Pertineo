import { createClient } from "npm:@supabase/supabase-js@2";
import webPush from "npm:web-push@3.6.7";

const supabaseUrl = Deno.env.get("SUPABASE_URL");
const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
const dispatchSecret = Deno.env.get("PUSH_DISPATCH_SECRET") ?? "";
const vapidPublicKey = Deno.env.get("PUSH_VAPID_PUBLIC_KEY") ?? "";
const vapidPrivateKey = Deno.env.get("PUSH_VAPID_PRIVATE_KEY") ?? "";
const vapidSubject = Deno.env.get("PUSH_VAPID_SUBJECT") ?? "";

if (!supabaseUrl || !serviceRoleKey) {
  throw new Error("Missing Supabase Edge Function credentials.");
}

const supabase = createClient(supabaseUrl, serviceRoleKey, {
  auth: { autoRefreshToken: false, persistSession: false }
});

const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

function jsonResponse(status: number, body: Record<string, unknown>) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" }
  });
}

function constantTimeEqual(left: string, right: string) {
  const encoder = new TextEncoder();
  const a = encoder.encode(left);
  const b = encoder.encode(right);
  let difference = a.length ^ b.length;
  for (let index = 0; index < Math.max(a.length, b.length); index++) {
    difference |= (a[index] ?? 0) ^ (b[index] ?? 0);
  }
  return difference === 0;
}

function supportedEndpoint(value: string) {
  try {
    const endpoint = new URL(value);
    const host = endpoint.hostname.toLowerCase();
    return endpoint.protocol === "https:" &&
      !endpoint.username &&
      !endpoint.password &&
      (!endpoint.port || endpoint.port === "443") &&
      !endpoint.hash &&
      ([
        "fcm.googleapis.com",
        "push.services.mozilla.com",
        "updates.push.services.mozilla.com",
        "web.push.apple.com"
      ].includes(host) || host.endsWith(".notify.windows.com"));
  } catch {
    return false;
  }
}

Deno.serve(async request => {
  if (request.method !== "POST") return jsonResponse(405, { error: "Method not allowed." });
  if (dispatchSecret.length < 32) return jsonResponse(503, { error: "Push delivery is not configured." });
  if (!constantTimeEqual(request.headers.get("authorization") ?? "", `Bearer ${dispatchSecret}`)) {
    return jsonResponse(401, { error: "Unauthorized." });
  }
  if (!vapidPublicKey || !vapidPrivateKey || !vapidSubject) {
    return jsonResponse(503, { error: "Push delivery is not configured." });
  }

  let body: { groupId?: unknown; authorId?: unknown };
  try {
    body = await request.json();
  } catch {
    return jsonResponse(400, { error: "Invalid request body." });
  }
  if (!body || typeof body !== "object" || Array.isArray(body) ||
      typeof body.groupId !== "string" || !UUID_PATTERN.test(body.groupId) ||
      typeof body.authorId !== "string" || !UUID_PATTERN.test(body.authorId)) {
    return jsonResponse(400, { error: "Invalid group or author." });
  }

  try {
    const { data: authorMembership, error: authorError } = await supabase
      .from("group_memberships")
      .select("user_id")
      .eq("group_id", body.groupId)
      .eq("user_id", body.authorId)
      .limit(1)
      .maybeSingle();
    if (authorError) throw authorError;
    if (!authorMembership) return jsonResponse(403, { error: "The author is not a group member." });

    const { count: membershipCount, data: memberships, error: membershipError } = await supabase
      .from("group_memberships")
      .select("user_id", { count: "exact" })
      .eq("group_id", body.groupId)
      .limit(1001);
    if (membershipError) throw membershipError;

    const groupMembers = memberships ?? [];
    const recipientIds = [...new Set(groupMembers
      .map(row => row.user_id)
      .filter(userId => userId !== body.authorId))];
    if (!recipientIds.length) return jsonResponse(200, { sent: 0, failed: 0 });

    const { data: subscriptions, error: subscriptionError } = await supabase
      .from("push_subscriptions")
      .select("endpoint,p256dh,auth")
      .in("user_id", recipientIds)
      .limit(501);
    if (subscriptionError) throw subscriptionError;

    const uniqueSubscriptions = [...new Map((subscriptions ?? [])
      .filter(subscription => supportedEndpoint(subscription.endpoint))
      .map(subscription => [subscription.endpoint, subscription])).values()];
    const overflow = (membershipCount ?? groupMembers.length) > 1000 || uniqueSubscriptions.length > 500;
    const targets = uniqueSubscriptions.slice(0, 500);
    if (!targets.length) return jsonResponse(200, { sent: 0, failed: overflow ? 1 : 0 });

    webPush.setVapidDetails(vapidSubject, vapidPublicKey, vapidPrivateKey);
    const payload = JSON.stringify({ groupId: body.groupId });
    const outcomes: string[] = [];
    for (let offset = 0; offset < targets.length; offset += 50) {
      const batch = await Promise.all(targets.slice(offset, offset + 50).map(async subscription => {
        try {
          await webPush.sendNotification({
            endpoint: subscription.endpoint,
            keys: { p256dh: subscription.p256dh, auth: subscription.auth }
          }, payload, { TTL: 3600, urgency: "normal" });
          return "sent";
        } catch (error) {
          const statusCode = error && typeof error === "object" && "statusCode" in error
            ? Number(error.statusCode)
            : 0;
          if (statusCode === 404 || statusCode === 410) {
            const { error: deleteError } = await supabase
              .from("push_subscriptions")
              .delete()
              .eq("endpoint", subscription.endpoint);
            if (deleteError) console.error("Could not remove expired push subscription.", deleteError.message);
          } else {
            console.error("Push delivery failed.", { status: statusCode });
          }
          return "failed";
        }
      }));
      outcomes.push(...batch);
    }

    const sent = outcomes.filter(outcome => outcome === "sent").length;
    const failed = outcomes.length - sent + (overflow ? 1 : 0);
    return jsonResponse(200, { sent, failed });
  } catch (error) {
    console.error("Push dispatch failed.", error instanceof Error ? error.message : String(error));
    return jsonResponse(500, { error: "Push delivery failed." });
  }
});
