from fastapi import FastAPI, Depends, HTTPException, Request, UploadFile, File, Form, Header
from fastapi.middleware.cors import CORSMiddleware
from .config import settings
from .db import supabase
from .auth import current_user, require_admin, require_role
from .schemas import (OrderCreate, PaymentInit, BankTransferCreate, CustomRequestCreate,
                      PayoutCreate, PayoutStatusUpdate, PaymentStatusUpdate, CustomRequestStatusUpdate, ReferralClaim, AdminDesignUpdate, AdminHotPickUpdate)
from .utils import owned_order, profile, PRICES, validate_category_level
import httpx, hashlib, hmac, secrets, uuid, os, re
from datetime import datetime, timezone, timedelta
from pydantic import BaseModel, Field
from html.parser import HTMLParser

app = FastAPI(title="Starlog API", version="2.0.0")
app.add_middleware(
    CORSMiddleware, allow_origins=settings.allowed_origins, allow_credentials=True,
    allow_methods=["*"], allow_headers=["*"]
)

@app.get("/health")
def health(): return {"status":"ok","service":"starlog-backend","version":"2.0.0"}


class AIChatRequest(BaseModel):
    message: str = Field(min_length=1, max_length=4000)
    history: list[dict] = Field(default_factory=list, max_length=12)

class _DocText(HTMLParser):
    def __init__(self):
        super().__init__(); self.parts=[]; self.skip=0
    def handle_starttag(self, tag, attrs):
        if tag in ("script", "style", "noscript"): self.skip += 1
    def handle_endtag(self, tag):
        if tag in ("script", "style", "noscript") and self.skip: self.skip -= 1
    def handle_data(self, data):
        if not self.skip and data.strip(): self.parts.append(data.strip())

_docs_cache = {"text": "", "loaded_at": 0.0, "source": "unavailable"}

async def _load_starlog_docs():
    """Load the published docs.html; refresh automatically after the configured TTL."""
    import time
    now = time.monotonic()
    ttl = max(0, min(int(settings.docs_cache_seconds), 3600))
    if _docs_cache["text"] and now - _docs_cache["loaded_at"] < ttl:
        return _docs_cache["text"], _docs_cache["source"]
    docs_url = settings.docs_url.strip() or settings.frontend_url.rstrip("/") + "/docs.html"
    try:
        async with httpx.AsyncClient(timeout=12, follow_redirects=True) as client:
            response = await client.get(docs_url)
            response.raise_for_status()
        parser = _DocText(); parser.feed(response.text)
        content = "\n".join(parser.parts).strip()
        if not content: raise ValueError("docs.html contains no readable text")
        _docs_cache.update(text=content[:50000], loaded_at=now, source=docs_url)
        return _docs_cache["text"], docs_url
    except Exception:
        if _docs_cache["text"]:
            return _docs_cache["text"], _docs_cache["source"]
        return "", docs_url

@app.post("/api/ai/chat")
async def starlog_ai_chat(payload: AIChatRequest, authorization: str | None = Header(default=None)):
    """Documentation-grounded assistant with permission-scoped live Starlog data."""
    if not settings.gemini_api_key:
        raise HTTPException(503, "Starlog AI is not configured yet. Add GEMINI_API_KEY to the backend environment.")
    docs, docs_source = await _load_starlog_docs()
    if not docs:
        raise HTTPException(503, "Starlog documentation is currently unavailable. Please try again later.")

    # Resolve identity from the caller's Supabase access token. No identity is inferred from chat text.
    live_context = ""
    user = None
    if authorization and authorization.lower().startswith("bearer "):
        from .auth import current_user, require_admin, require_role
        try:
            user = await current_user(authorization)
        except HTTPException:
            user = None

    message_lower = payload.message.lower()
    wants_admin = any(x in message_lower for x in ("registered today", "registrations", "sales report", "revenue", "marketplace activity", "total sales", "how much revenue"))
    wants_orders = any(x in message_lower for x in ("my order", "my orders", "order status", "my payment", "my payments", "payment status", "transaction status"))
    wants_ebooks = any(x in message_lower for x in ("ebook", "e-book", "ebooks", "e-books"))
    wants_seller = any(x in message_lower for x in ("seller information", "seller details", "who is the seller", "seller contact", "seller profile"))
    wants_products = any(x in message_lower for x in ("show me", "find", "search", "looking for", "under ₦", "under naira", "products", "designs", "laptops"))

    if wants_admin:
        if not user:
            live_context = "LIVE DATABASE: Administrator data was not queried because the user is not authenticated. Tell them to sign in with an authorized administrator account."
        else:
            from .auth import require_admin
            try:
                await require_admin(user)
                now = datetime.now(timezone.utc)
                day_start = now.replace(hour=0, minute=0, second=0, microsecond=0).isoformat()
                month_start = now.replace(day=1, hour=0, minute=0, second=0, microsecond=0).isoformat()
                registrations = supabase.table("profiles").select("id", count="exact").gte("created_at", day_start).execute().count or 0
                paid = supabase.table("payments").select("amount,currency,created_at", count="exact").eq("payment_status", "Successful").gte("created_at", month_start).execute()
                revenue_by_currency = {}
                for row in (paid.data or []):
                    cur = row.get("currency") or settings.currency
                    revenue_by_currency[cur] = revenue_by_currency.get(cur, 0) + float(row.get("amount") or 0)
                order_counts = supabase.table("orders").select("id", count="exact").gte("created_at", month_start).execute().count or 0
                active_designs = supabase.table("templates").select("id", count="exact").eq("is_active", True).execute().count or 0
                live_context = f"VERIFIED ADMIN DATABASE DATA (UTC): registrations_today={registrations}; successful_payment_revenue_this_month_by_currency={revenue_by_currency}; orders_created_this_month={order_counts}; active_marketplace_designs={active_designs}. These are live query results, not estimates."
            except HTTPException:
                live_context = "LIVE DATABASE: Administrator data was not queried because this account does not have administrator privileges. Do not reveal or estimate admin data."
            except Exception:
                live_context = "LIVE DATABASE: Administrator query failed. Explain that current administrator data is unavailable; do not invent figures."
    elif wants_orders:
        if not user:
            live_context = "LIVE DATABASE: Customer order/payment data was not queried because the user is not signed in. Ask them to sign in."
        else:
            try:
                order_rows = supabase.table("orders").select("id,total_price,currency,order_status,created_at").eq("user_id", user["id"]).order("created_at", desc=True).limit(10).execute().data or []
                payment_rows = supabase.table("payments").select("order_id,amount,currency,payment_status,payment_method,transaction_reference,payment_date").eq("user_id", user["id"]).order("payment_date", desc=True).limit(10).execute().data or []
                live_context = "LIVE CUSTOMER DATA (only this signed-in customer's records): orders=" + str(order_rows) + "; payments=" + str(payment_rows)
            except Exception:
                live_context = "LIVE DATABASE: Your order/payment records could not be retrieved right now. Do not guess their status."
    elif wants_seller:
        live_context = "LIVE DATABASE: The current Starlog schema does not contain a seller/business profile directory. Do not infer seller identities or disclose private profile fields. Explain that public seller profiles are not available in the current database schema."
    elif wants_products or wants_ebooks:
        try:
            query = payload.message
            query = payload.message
            max_price = None
            price_match = re.search(r"\bunder\s*[₦N]?\s*([\d,]+)", query, re.I)
            if price_match:
                max_price = float(price_match.group(1).replace(",", ""))
            rows = supabase.rpc("search_templates", {"q": query, "p_category": None, "p_subcategory": None, "min_price": None, "max_price": max_price, "min_rating": None, "sort": "relevance", "page_limit": 12, "page_offset": 0}).execute().data or []
            if wants_ebooks:
                # This project schema currently models eBook cover designs, not downloadable eBook inventory.
                rows = [r for r in rows if "ebook" in str(r.get("title", "")).lower() or "ebook" in str(r.get("subcategory_name", "")).lower()]
                live_context = "LIVE DATABASE: The current Starlog schema has an eBook-cover design category but no separate downloadable eBook inventory table. Matching catalogue items (if any) are eBook-cover designs, not downloadable books. "
            else:
                live_context = "LIVE PUBLIC CATALOGUE RESULTS (public product fields only): "
            public_rows = [{k:r.get(k) for k in ("id","title","description","price","currency","preview_image","category_name","subcategory_name")} for r in rows[:12]]
            live_context += str(public_rows)
        except Exception:
            live_context = "LIVE DATABASE: The public catalogue search is unavailable right now. Do not invent product listings or prices."

    system_instruction = (
        "You are Starlog's helpful website assistant. Answer naturally and clearly. "
        "Treat the supplied Starlog documentation as the only authoritative source for claims about Starlog's current features, prices, policies, processes, and support instructions. "
        "Do not invent undocumented Starlog features, prices, policies, URLs, or account-specific facts. "
        "If the documentation does not contain the answer, say that it is not specified in the current Starlog documentation. "
        "You may answer general educational questions using your general knowledge, while distinguishing general advice from official Starlog information. "
        "Never claim to have accessed a user's account, orders, payments, or live database. Do not request passwords, OTPs, or payment card details. "
        "Use concise, friendly language. If LIVE DATABASE data is supplied, use it for current records and state clearly when it is unavailable or access is denied. Never claim a query succeeded if the context says it did not. "
        "Never disclose administrator information to customers, and never disclose another customer's private records.\n\nSTARLOG DOCUMENTATION (latest retrieved copy):\n" + docs + ("\n\n" + live_context if live_context else "")
    )
    contents = [{"role": "user", "parts": [{"text": system_instruction}]}]
    for item in payload.history[-10:]:
        role = "model" if item.get("role") == "assistant" else "user"
        text_value = str(item.get("text", ""))[:3000]
        if text_value: contents.append({"role": role, "parts": [{"text": text_value}]})
    contents.append({"role": "user", "parts": [{"text": payload.message}]})
    url = f"https://generativelanguage.googleapis.com/v1beta/models/{settings.gemini_model}:generateContent"
    try:
        async with httpx.AsyncClient(timeout=35) as client:
            response = await client.post(url, params={"key": settings.gemini_api_key}, json={
                "systemInstruction": {"parts": [{"text": system_instruction}]},
                "contents": contents[1:],
                "generationConfig": {"temperature": 0.3, "maxOutputTokens": 900}
            })
        if response.status_code >= 400:
            raise HTTPException(502, "The AI service could not complete the request. Please try again.")
        body = response.json()
        answer = "".join(part.get("text", "") for part in body.get("candidates", [{}])[0].get("content", {}).get("parts", []))
        if not answer.strip(): raise ValueError("Empty Gemini response")
        return {"answer": answer.strip(), "knowledge_source": "docs.html + Gemini" + (" + live Supabase" if live_context else ""), "documentation_loaded": True, "database_context_used": bool(live_context)}
    except HTTPException:
        raise
    except Exception:
        raise HTTPException(502, "Starlog AI is temporarily unavailable. Please try again shortly.")

@app.get("/api/ai/status")
async def starlog_ai_status():
    docs, source = await _load_starlog_docs()
    return {"available": bool(settings.gemini_api_key and docs), "gemini_configured": bool(settings.gemini_api_key), "documentation_loaded": bool(docs), "documentation_source": source if docs else None}

@app.get("/api/config/public")
def public_config():
    return {
        "paystack_public_key": settings.paystack_public_key,
        "currency": settings.currency,
        "bank_name": settings.bank_name,
        "bank_account_number": settings.bank_account_number,
        "bank_account_name": settings.bank_account_name,
        "referral_reward_ngn": settings.referral_reward_ngn,
    }

@app.get("/api/pricing")
def pricing(): return {"currency":settings.currency,"prices":PRICES,"referral_reward":settings.referral_reward_ngn}

async def paystack_request(method: str, path: str, payload=None):
    if not settings.paystack_secret_key:
        raise HTTPException(503, "Paystack is not configured")
    headers={"Authorization":f"Bearer {settings.paystack_secret_key}","Content-Type":"application/json"}
    async with httpx.AsyncClient(timeout=25) as client:
        r=await client.request(method, settings.paystack_base_url+path, json=payload, headers=headers)
    if r.status_code >= 400:
        raise HTTPException(502, "Paystack request failed")
    body=r.json()
    if not body.get("status"):
        raise HTTPException(502, body.get("message") or "Paystack request failed")
    return body.get("data") or {}

async def verify_and_settle(reference: str):
    rows=supabase.table("payments").select("*").eq("transaction_reference",reference).limit(1).execute().data
    if not rows: raise HTTPException(404,"Payment not found")
    payment=rows[0]
    data=await paystack_request("GET",f"/transaction/verify/{reference}")
    expected_kobo=int(round(float(payment["amount"])*100))
    if data.get("status") != "success":
        return {"verified":False,"status":data.get("status","failed")}
    if int(data.get("amount",-1)) != expected_kobo or data.get("currency") != payment["currency"]:
        raise HTTPException(400,"Payment amount or currency does not match the order")
    # Idempotent: repeated webhook/callback verification is safe.
    supabase.table("payments").update({
        "payment_status":"Successful", "payment_date":datetime.now(timezone.utc).isoformat()
    }).eq("id",payment["id"]).neq("payment_status","Successful").execute()
    return {"verified":True,"order_id":payment["order_id"],"reference":reference}

@app.get("/api/templates/search")
async def search_templates(
    q: str = "",
    category: str | None = None,
    subcategory: str | None = None,
    level: str | None = None,
    sort: str = "relevance",
    limit: int = 48,
    offset: int = 0,
):
    """Search the live Supabase templates catalogue for the public marketplace."""
    limit = max(1, min(limit, 100))
    offset = max(0, offset)
    allowed_levels = {"SIMPLE", "CLASSIC", "PREMIUM", "SUPA"}
    if level and level.upper() not in allowed_levels:
        raise HTTPException(400, "Invalid design level")

    sort_map = {
        "relevance": "relevance",
        "price-asc": "price_low",
        "price-desc": "price_high",
        "newest": "newest",
        "popular": "popular",
    }

    try:
        result = supabase.rpc("search_templates", {
            "q": q.strip() or None,
            "p_category": category if category and category != "All" else None,
            "p_subcategory": subcategory if subcategory and subcategory != "All" else None,
            "min_price": None,
            "max_price": None,
            "min_rating": None,
            "sort": sort_map.get(sort, "relevance"),
            "page_limit": 100,
            "page_offset": 0,
        }).execute()
    except Exception as exc:
        raise HTTPException(502, f"Catalogue search failed: {exc}")

    rows = result.data or []
    requested_level = level.upper() if level else None
    if requested_level:
        level_rows = supabase.table("templates").select("id").eq("is_active", True).eq("complexity_level", requested_level).execute().data or []
        allowed_ids = {str(r["id"]) for r in level_rows}
        rows = [r for r in rows if str(r.get("id")) in allowed_ids]

    return rows[offset:offset + limit]


@app.get("/api/me")
async def me(user=Depends(current_user)): return profile(user["id"])

@app.get("/api/dashboard")
async def dashboard(user=Depends(current_user)):
    """Return the authenticated user's dashboard from live backend data.

    This endpoint intentionally contains no demo/sample values. Counts, recent
    orders, notifications, completed designs and referral balances all come
    from the authenticated user's database records.
    """
    uid = user["id"]

    prof = profile(uid)

    recent_orders = supabase.table("orders").select(
        "id,total_price,currency,order_status,complexity_level,is_custom,brief,created_at,template_id,templates(title,preview_image),categories(name),subcategories(name)"
    ).eq("user_id", uid).order("created_at", desc=True).limit(8).execute().data or []

    total_orders = supabase.table("orders").select("id").eq("user_id", uid).execute().data or []
    in_progress_orders = supabase.table("orders").select("id").eq("user_id", uid).in_("order_status", ["Paid", "In Progress"]).execute().data or []
    completed_orders = supabase.table("orders").select("id").eq("user_id", uid).eq("order_status", "Completed").execute().data or []
    completed_designs = supabase.table("completed_designs").select("id").eq("user_id", uid).execute().data or []

    notifications = supabase.table("notifications").select(
        "id,title,message,type,is_read,created_at"
    ).eq("user_id", uid).order("created_at", desc=True).limit(10).execute().data or []

    referral_rows = supabase.table("referrals").select(
        "id,reward_amount,reward_status,purchase_verified,created_at,rewarded_at,purchase_date,qualifying_order_id"
    ).eq("referrer_user_id", uid).order("created_at", desc=True).limit(20).execute().data or []

    available = supabase.rpc("available_referral_balance", {"_user_id": uid}).execute().data
    try:
        available = float(available or 0)
    except (TypeError, ValueError):
        available = 0.0

    earned = sum(
        float(row.get("reward_amount") or 0)
        for row in referral_rows
        if row.get("reward_status") == "Credited"
    )
    successful = sum(1 for row in referral_rows if row.get("reward_status") == "Credited")
    pending = sum(1 for row in referral_rows if row.get("reward_status") == "Pending")
    eligible = available >= settings.payout_amount_ngn

    # Read the public referral-program switch from the database when available.
    referral_enabled = True
    try:
        setting = supabase.table("app_settings").select("value").eq(
            "key", "referral_program_enabled"
        ).limit(1).execute().data
        if setting:
            referral_enabled = str(setting[0].get("value", "true")).lower() == "true"
    except Exception:
        # Keep the configured default if the optional setting is unavailable.
        referral_enabled = True

    code = prof.get("referral_code")
    referral_link = settings.frontend_url.rstrip("/") + "/signup.html?ref=" + str(code or "")

    return {
        "user": {
            "id": uid,
            "name": prof.get("full_name") or "Starlog User",
            "email": prof.get("email") or user.get("email") or "",
            "referral_code": code,
        },
        "stats": {
            "total_orders": len(total_orders),
            "in_progress": len(in_progress_orders),
            "completed": len(completed_orders),
            "downloads": len(completed_designs),
        },
        "orders": recent_orders,
        "notifications": notifications,
        "referrals": {
            "enabled": referral_enabled,
            "code": code,
            "link": referral_link,
            "rows": referral_rows,
            "total": len(referral_rows),
            "successful": successful,
            "pending": pending,
            "earned": earned,
            "available": available,
            "eligible": eligible,
            "reward_amount": settings.referral_reward_ngn,
            "payout_amount": settings.payout_amount_ngn,
        },
    }


@app.post("/api/referrals/claim")
async def claim_referral(payload: ReferralClaim, user=Depends(current_user)):
    uid=user["id"]
    code=payload.referral_code.strip().upper()
    ref=supabase.table("profiles").select("id,referral_code").eq("referral_code",code).limit(1).execute().data
    if not ref: raise HTTPException(404,"Referral code not found")
    referrer=ref[0]["id"]
    if referrer == uid: raise HTTPException(400,"Self-referrals are not allowed")
    existing=supabase.table("referrals").select("id").eq("referred_user_id",uid).limit(1).execute().data
    if existing: return {"attributed":False,"reason":"already_attributed"}
    own=supabase.table("profiles").select("referred_by").eq("id",uid).single().execute().data
    if own and own.get("referred_by"): return {"attributed":False,"reason":"already_attributed"}
    supabase.table("profiles").update({"referred_by":referrer}).eq("id",uid).execute()
    amount=settings.referral_reward_ngn
    supabase.table("referrals").insert({"referrer_user_id":referrer,"referred_user_id":uid,"referral_code":code,"reward_amount":amount}).execute()
    return {"attributed":True}

@app.get("/api/referrals/summary")
async def referral_summary(user=Depends(current_user)):
    uid=user["id"]
    rows=supabase.table("referrals").select("id,reward_amount,reward_status,purchase_verified,created_at,referred_user_id").eq("referrer_user_id",uid).execute().data or []
    available=supabase.rpc("available_referral_balance",{"_user_id":uid}).execute().data
    try: available=float(available or 0)
    except: available=0
    eligible=available >= settings.payout_amount_ngn
    code=profile(uid).get("referral_code")
    return {"code":code,"link":settings.frontend_url.rstrip("/")+"/signup.html?ref="+str(code or ""),"rows":rows,"total":len(rows),
            "credited":sum(1 for r in rows if r.get("reward_status")=="Credited"),
            "earned":sum(float(r.get("reward_amount") or 0) for r in rows if r.get("reward_status")=="Credited"),
            "available":available,"eligible":eligible,"payout_amount":settings.payout_amount_ngn}

@app.post("/api/orders")
async def create_order(payload: OrderCreate, user=Depends(current_user)):
    if payload.is_custom and payload.template_id: raise HTTPException(400,"Custom orders cannot include template_id")
    if not payload.is_custom and not payload.template_id: raise HTTPException(400,"template_id is required")
    if payload.is_custom and not payload.brief: raise HTTPException(400,"brief is required")
    level=payload.complexity_level
    if not level: raise HTTPException(400,"complexity_level is required")
    list_price=validate_category_level(payload.category_id, payload.subcategory_id, level, payload.template_id)
    price=float(list_price)
    discount_percent=0
    # 8% off first design purchase for referred users (referred_by set at signup).
    try:
        prof=supabase.table("profiles").select("referred_by").eq("id",user["id"]).limit(1).execute().data or []
        referred=bool(prof and prof[0].get("referred_by"))
        if referred:
            prior=supabase.table("orders").select("id", count="exact").eq("user_id",user["id"]).in_(
                "order_status", ["Pending","Paid","In Progress","Completed"]
            ).execute()
            prior_count=getattr(prior, "count", None)
            if prior_count is None:
                prior_count=len(prior.data or [])
            if int(prior_count or 0) == 0:
                discount_percent=int(getattr(settings, "referral_discount_percent", 8) or 8)
                price=round(price * (100 - discount_percent) / 100.0, 2)
    except Exception:
        discount_percent=0
        price=float(list_price)
    order={"user_id":user["id"],"template_id":payload.template_id,"is_custom":payload.is_custom,
           "complexity_level":level.upper(),"category_id":payload.category_id,"subcategory_id":payload.subcategory_id,
           "brief":payload.brief,"total_price":price,"currency":settings.currency,"order_status":"Pending",
           "discount_percent":discount_percent,"list_price":float(list_price)}
    try:
        r=supabase.table("orders").insert(order).execute()
    except Exception:
        # Fallback if discount columns are not migrated yet
        order.pop("discount_percent", None)
        order.pop("list_price", None)
        r=supabase.table("orders").insert(order).execute()
    if not r.data: raise HTTPException(500,"Could not create order")
    row=r.data[0]
    row["discount_percent"]=discount_percent
    row["list_price"]=float(list_price)
    return row

@app.get("/api/orders")
async def my_orders(user=Depends(current_user)):
    return supabase.table("orders").select("id,total_price,currency,order_status,complexity_level,is_custom,brief,created_at,template_id,templates(title,preview_image),categories(name),subcategories(name)").eq("user_id",user["id"]).order("created_at",desc=True).execute().data

@app.get("/api/orders/{order_id}")
async def get_order(order_id:str,user=Depends(current_user)):
    return owned_order(user["id"],order_id)

@app.post("/api/payments/initialize")
async def initialize_payment(payload: PaymentInit,user=Depends(current_user)):
    order=owned_order(user["id"],payload.order_id)
    if order["order_status"] in ("Cancelled","Completed","Paid","In Progress"): raise HTTPException(400,"Order cannot be paid")
    email=payload.email or user.get("email")
    if not email: raise HTTPException(400,"Email is required for Paystack")
    reference=f"STARLOG-{order['id'][:8]}-{secrets.token_hex(6).upper()}"
    data=await paystack_request("POST","/transaction/initialize",{
        "email":email,"amount":int(round(float(order["total_price"])*100)),"currency":order["currency"],
        "reference":reference,"channels":["card"],
        "callback_url":settings.frontend_url.rstrip('/')+"/payment.html?order="+order["id"],
        "metadata":{"order_id":order["id"],"user_id":user["id"],"product_amount":str(order["total_price"])}
    })
    supabase.table("payments").insert({"order_id":order["id"],"user_id":user["id"],"amount":order["total_price"],"currency":order["currency"],"payment_method":"card","transaction_reference":reference,"payment_status":"Pending"}).execute()
    return {"authorization_url":data.get("authorization_url"),"access_code":data.get("access_code"),"reference":reference,"public_key":settings.paystack_public_key}

@app.post("/api/payments/bank-transfer")
async def create_bank_transfer(payload:BankTransferCreate,user=Depends(current_user)):
    order=owned_order(user["id"],payload.order_id)
    if order["order_status"] != "Pending":
        raise HTTPException(400,"Order is not awaiting payment")

    email=user.get("email")
    if not email:
        raise HTTPException(400,"Email is required for Paystack")

    # Paystack Pay with Transfer creates a temporary account specifically for
    # this transaction. Do not use the fixed bank_account_number settings here.
    # Reuse an existing pending Paystack reference when possible so repeated
    # clicks do not create multiple charges for the same order.
    existing=supabase.table("payments").select("id,payment_status,transaction_reference").eq("order_id",order["id"]).eq("payment_method","bank_transfer").in_("payment_status",["Pending"]).limit(1).execute().data
    if existing:
        ref=existing[0]["transaction_reference"]
        try:
            data=await paystack_request("GET",f"/charge/{ref}")
            return {
                "payment_id":existing[0]["id"],
                "reference":ref,
                "status":data.get("status","pending_bank_transfer"),
                "display_text":data.get("display_text") or "Please make a transfer to the account specified.",
                "account_name":data.get("account_name"),
                "account_number":data.get("account_number"),
                "bank":data.get("bank") or {},
                "account_expires_at":data.get("account_expires_at"),
                "amount":order["total_price"],
                "transaction_reference":data.get("transaction_reference") or ref,
            }
        except HTTPException:
            # If the old Paystack charge can no longer be queried, allow a new
            # charge only after the old local pending record is marked failed.
            supabase.table("payments").update({"payment_status":"Failed"}).eq("id",existing[0]["id"]).execute()

    expires_at=(datetime.now(timezone.utc).replace(microsecond=0) + timedelta(minutes=24)).isoformat().replace("+00:00","Z")
    ref=f"STARLOG-BT-{order['id'][:8]}-{secrets.token_hex(6).upper()}"
    data=await paystack_request("POST","/charge",{
        "email":email,
        "amount":int(round(float(order["total_price"])*100)),
        "currency":order["currency"],
        "reference":ref,
        "bank_transfer":{"account_expires_at":expires_at},
        "metadata":{"order_id":order["id"],"user_id":user["id"],"product_amount":str(order["total_price"])}
    })

    paystack_ref=data.get("reference") or ref
    r=supabase.table("payments").insert({
        "order_id":order["id"],
        "user_id":user["id"],
        "amount":order["total_price"],
        "currency":order["currency"],
        "payment_method":"bank_transfer",
        "transaction_reference":paystack_ref,
        "payment_status":"Pending"
    }).execute()

    return {
        "payment_id":r.data[0]["id"] if r.data else None,
        "reference":paystack_ref,
        "status":data.get("status","pending_bank_transfer"),
        "display_text":data.get("display_text") or "Please make a transfer to the account specified.",
        "account_name":data.get("account_name"),
        "account_number":data.get("account_number"),
        "bank":data.get("bank") or {},
        "account_expires_at":data.get("account_expires_at"),
        "amount":order["total_price"],
        "transaction_reference":data.get("transaction_reference") or paystack_ref,
    }

@app.get("/api/payments/verify/{reference}")
async def verify_payment(reference:str,user=Depends(current_user)):
    rows=supabase.table("payments").select("*").eq("transaction_reference",reference).eq("user_id",user["id"]).limit(1).execute().data
    if not rows: raise HTTPException(404,"Payment not found")
    return await verify_and_settle(reference)

@app.post("/api/payments/webhook")
async def paystack_webhook(request:Request):
    raw=await request.body(); signature=request.headers.get("x-paystack-signature","")
    if not settings.paystack_secret_key or not hmac.compare_digest(hmac.new(settings.paystack_secret_key.encode(),raw,hashlib.sha512).hexdigest(),signature):
        raise HTTPException(401,"Invalid signature")
    event=await request.json(); data=event.get("data") or {}
    if event.get("event")=="charge.success" and data.get("reference"):
        try: await verify_and_settle(data["reference"])
        except HTTPException: pass
    elif event.get("event") in {"transfer.success","transfer.failed","transfer.reversed"}:
        ref=data.get("reference")
        if ref:
            status={"transfer.success":"Paid","transfer.failed":"Rejected","transfer.reversed":"Cancelled"}[event["event"]]
            supabase.table("payout_requests").update({"status":status,"processed_at":datetime.now(timezone.utc).isoformat()}).eq("transfer_reference",ref).execute()
    elif event.get("event")=="bank.transfer.rejected" and data.get("reference"):
        supabase.table("payments").update({"payment_status":"Failed"}).eq("transaction_reference",data["reference"]).eq("payment_method","bank_transfer").execute()
    return {"received":True}

@app.post("/api/admin/payments/{payment_id}/verify")
async def admin_verify_payment(payment_id:str,user=Depends(require_role("super_admin"))):
    rows=supabase.table("payments").select("*").eq("id",payment_id).limit(1).execute().data
    if not rows: raise HTTPException(404,"Payment not found")
    p=rows[0]
    if p["payment_method"] != "bank_transfer": raise HTTPException(400,"Only manual bank transfers can be manually verified")
    supabase.table("payments").update({"payment_status":"Successful","payment_date":datetime.now(timezone.utc).isoformat()}).eq("id",payment_id).execute()
    return {"ok":True}

@app.post("/api/payouts")
async def request_payout(payload:PayoutCreate,user=Depends(current_user)):
    uid=user["id"]
    # Backend decides both eligibility and the fixed reward amount.
    available=supabase.rpc("available_referral_balance",{"_user_id":uid}).execute().data
    available=float(available or 0)
    if available < settings.payout_amount_ngn: raise HTTPException(400,"You are not eligible for a payout yet")
    pending=supabase.table("payout_requests").select("id").eq("user_id",uid).in_("status",["Pending","Processing"]).limit(1).execute().data
    if pending: raise HTTPException(409,"You already have a pending payout request")
    r=supabase.table("payout_requests").insert({"user_id":uid,"amount":settings.payout_amount_ngn,"bank_name":payload.bank_name,"account_number":payload.account_number,"account_name":payload.account_name,"status":"Pending"}).execute()
    if not r.data: raise HTTPException(500,"Could not create payout request")
    return r.data[0]

@app.get("/api/payouts")
async def my_payouts(user=Depends(current_user)):
    return supabase.table("payout_requests").select("*").eq("user_id",user["id"]).order("created_at",desc=True).execute().data

@app.post("/api/admin/payouts/{payout_id}/process")
async def process_payout(payout_id:str,user=Depends(require_role("super_admin"))):
    rows=supabase.table("payout_requests").select("*").eq("id",payout_id).limit(1).execute().data
    if not rows: raise HTTPException(404,"Payout not found")
    p=rows[0]
    if p["status"] not in ("Pending",): raise HTTPException(400,"Payout is not pending")
    banks=await paystack_request("GET","/bank?country=nigeria&perPage=100")
    bank_code=None
    bank_rows = banks if isinstance(banks,list) else banks.get("data",[]) if isinstance(banks,dict) else []
    for b in bank_rows:
        if str(b.get("name","")).strip().lower()==p["bank_name"].strip().lower(): bank_code=b.get("code")
    if not bank_code: raise HTTPException(400,"Bank not found in Paystack bank list")
    recipient=await paystack_request("POST","/transferrecipient",{"type":"nuban","name":p["account_name"],"account_number":p["account_number"],"bank_code":bank_code,"currency":"NGN"})
    transfer=await paystack_request("POST","/transfer",{"source":"balance","amount":int(settings.payout_amount_ngn*100),"recipient":recipient["recipient_code"],"reason":"Starlog referral reward","reference":"STARLOG-PAYOUT-"+payout_id[:8].upper()})
    supabase.table("payout_requests").update({"status":"Processing","transfer_reference":transfer.get("reference")}).eq("id",payout_id).execute()
    return {"status":"Processing","reference":transfer.get("reference")}

@app.get("/api/admin/orders")
async def admin_orders(user=Depends(require_role("graphics_admin"))):
    return supabase.table("orders").select("*,profiles(full_name,email),templates(title)").order("created_at",desc=True).execute().data

@app.patch("/api/admin/orders/{order_id}")
async def admin_order_status(order_id:str, request:Request, user=Depends(require_role("graphics_admin"))):
    body=await request.json(); status=body.get("order_status")
    allowed={"Pending","Paid","In Progress","Completed","Cancelled"}
    if status not in allowed: raise HTTPException(400,"Invalid order status")
    r=supabase.table("orders").update({"order_status":status}).eq("id",order_id).execute()
    if not r.data: raise HTTPException(404,"Order not found")
    return r.data[0]

@app.get("/api/admin/payouts")
async def admin_payouts(user=Depends(require_role("super_admin"))):
    return supabase.table("payout_requests").select("*,profiles(full_name,email)").order("created_at",desc=True).execute().data

@app.patch("/api/admin/payouts/{payout_id}")
async def admin_payout_status(payout_id:str,payload:PayoutStatusUpdate,user=Depends(require_role("super_admin"))):
    r=supabase.table("payout_requests").update({"status":payload.status,"admin_note":payload.admin_note}).eq("id",payout_id).execute()
    if not r.data: raise HTTPException(404,"Payout not found")
    return r.data[0]

@app.get("/api/admin/payments")
async def admin_payments(user=Depends(require_role("super_admin"))):
    return supabase.table("payments").select("*,orders(id,total_price,order_status),profiles(full_name,email)").order("created_at",desc=True).execute().data

@app.post("/api/custom-requests")
async def create_custom_request(payload:CustomRequestCreate,user=Depends(current_user)):
    order=owned_order(user["id"],payload.order_id)
    if order["order_status"] not in ("Paid","In Progress","Completed"): raise HTTPException(400,"Payment must be verified before submitting a customization request")
    r=supabase.table("custom_requests").insert({"order_id":order["id"],"user_id":user["id"],"instructions":payload.instructions,"status":"Pending"}).execute()
    if not r.data: raise HTTPException(500,"Could not create customization request")
    return r.data[0]

@app.post("/api/custom-requests/{request_id}/files")
async def upload_custom_request_file(request_id:str,file:UploadFile=File(...),user=Depends(current_user)):
    row=supabase.table("custom_requests").select("id,order_id,user_id").eq("id",request_id).eq("user_id",user["id"]).limit(1).execute().data
    if not row: raise HTTPException(404,"Customization request not found")
    allowed={"image/png","image/jpeg","application/pdf"}
    if file.content_type not in allowed: raise HTTPException(400,"Only PNG, JPG/JPEG or PDF files are allowed")
    data=await file.read()
    if len(data)>10*1024*1024: raise HTTPException(413,"File is too large")
    path=f"{user['id']}/{request_id}/{uuid.uuid4().hex}-{os.path.basename(file.filename or 'file')}"
    supabase.storage.from_(settings.customer_upload_bucket).upload(path,data,{"content-type":file.content_type,"upsert":False})
    current=supabase.table("custom_requests").select("additional_files").eq("id",request_id).single().execute().data
    files=list(current.get("additional_files") or [])
    files.append(path)
    supabase.table("custom_requests").update({"additional_files":files}).eq("id",request_id).execute()
    return {"path":path}

@app.get("/api/custom-requests")
async def my_custom_requests(user=Depends(current_user)):
    return supabase.table("custom_requests").select("*,orders(id,total_price,order_status,templates(title))").eq("user_id",user["id"]).order("created_at",desc=True).execute().data

@app.get("/api/admin/custom-requests")
async def admin_custom_requests(user=Depends(require_role("graphics_admin"))):
    return supabase.table("custom_requests").select("*,profiles(full_name,email),orders(id,total_price,order_status,templates(title))").order("created_at",desc=True).execute().data

@app.patch("/api/admin/custom-requests/{request_id}")
async def admin_custom_request_status(request_id:str,payload:CustomRequestStatusUpdate,user=Depends(require_role("graphics_admin"))):
    r=supabase.table("custom_requests").update({"status":payload.status}).eq("id",request_id).execute()
    if not r.data: raise HTTPException(404,"Customization request not found")
    return r.data[0]


def _admin_slug(title: str) -> str:
    base = re.sub(r"[^a-z0-9]+", "-", title.lower()).strip("-") or "design"
    slug = base
    n = 2
    while supabase.table("templates").select("id").eq("slug", slug).limit(1).execute().data:
        slug = f"{base}-{n}"
        n += 1
    return slug


def _level_allowed(category_id: str, subcategory_id: str | None, level: str):
    return validate_category_level(category_id, subcategory_id, level)


async def _read_image(file: UploadFile):
    allowed = {
        "image/png": ".png",
        "image/jpeg": ".jpg",
        "image/webp": ".webp",
    }
    if file.content_type not in allowed:
        raise HTTPException(400, "Only PNG, JPG/JPEG or WebP files are allowed")
    data = await file.read()
    if len(data) > 8 * 1024 * 1024:
        raise HTTPException(413, "Image is too large (maximum 8 MB)")
    return data, allowed[file.content_type], file.content_type


async def _replace_storage_image(bucket: str, base_path: str, data: bytes, ext: str, content_type: str):
    # Remove both possible extensions so replacing PNG with JPG (or vice versa)
    # never leaves an old public image behind.
    for old_ext in (".png", ".jpg"):
        try:
            supabase.storage.from_(bucket).remove([base_path + old_ext])
        except Exception:
            pass
    path = base_path + ext
    supabase.storage.from_(bucket).upload(
        path, data, {"content-type": content_type, "upsert": True}
    )
    return path


@app.post("/api/admin/designs/upload")
async def admin_design_upload(
    category_id: str = Form(...),
    subcategory_id: str | None = Form(None),
    title: str = Form(...),
    description: str = Form(""),
    complexity_level: str = Form("CLASSIC"),
    file: UploadFile = File(...),
    original_file: UploadFile | None = File(None),
    user=Depends(require_role("graphics_admin")),
):
    level = complexity_level.strip().title()
    if level not in PRICES:
        raise HTTPException(400, "Invalid design level")
    # This applies the same category/level rules used for customer orders.
    price = _level_allowed(category_id, subcategory_id or None, level)
    data, ext, content_type = await _read_image(file)

    design_id = str(uuid.uuid4())
    preview_path = f"admin/{design_id}/preview{ext}"
    supabase.storage.from_(settings.design_preview_bucket).upload(
        preview_path, data, {"content-type": content_type, "upsert": False}
    )
    public_url = f"{settings.supabase_url}/storage/v1/object/public/{settings.design_preview_bucket}/{preview_path}"

    original_path = None
    if original_file and original_file.filename:
        original_data = await original_file.read()
        if len(original_data) > 50 * 1024 * 1024:
            raise HTTPException(413, "Original design file is too large (maximum 50 MB)")
        original_ext = os.path.splitext(original_file.filename)[1].lower()[:10]
        if not original_ext:
            original_ext = ".bin"
        original_path = f"admin/{design_id}/source{original_ext}"
        supabase.storage.from_(settings.original_design_bucket).upload(
            original_path,
            original_data,
            {"content-type": original_file.content_type or "application/octet-stream", "upsert": False},
        )

    r = supabase.table("templates").insert({
        "id": design_id,
        "category_id": category_id,
        "subcategory_id": subcategory_id or None,
        "title": title.strip(),
        "slug": _admin_slug(title),
        "description": description.strip(),
        "preview_image": public_url,
        "original_design_file": original_path,
        "price": price,
        "currency": "NGN",
        "complexity_level": level.upper(),
        "is_active": True,
    }).execute()
    if not r.data:
        raise HTTPException(500, "Could not save design metadata")
    return r.data[0]


@app.get("/api/admin/designs")
async def admin_designs(user=Depends(require_role("graphics_admin"))):
    return supabase.table(
        "templates"
    ).select(
        "id,category_id,subcategory_id,title,slug,description,preview_image,original_design_file,price,currency,complexity_level,rating,number_of_sales,number_of_downloads,is_featured,is_active,created_at,updated_at,categories(name),subcategories(name)"
    ).order("created_at", desc=True).execute().data


@app.patch("/api/admin/designs/{design_id}")
async def admin_update_design(
    design_id: str,
    payload: AdminDesignUpdate,
    user=Depends(require_role("graphics_admin")),
):
    current = supabase.table("templates").select(
        "id,category_id,subcategory_id,complexity_level,is_active"
    ).eq("id", design_id).limit(1).execute().data
    if not current:
        raise HTTPException(404, "Design not found")
    cur = current[0]
    category_id = payload.category_id or cur["category_id"]
    subcategory_id = payload.subcategory_id if payload.subcategory_id is not None else cur.get("subcategory_id")
    level = (payload.complexity_level or cur["complexity_level"]).title()
    price = _level_allowed(category_id, subcategory_id, level)

    update = {}
    if payload.title is not None:
        update["title"] = payload.title.strip()
    if payload.description is not None:
        update["description"] = payload.description.strip()
    if payload.category_id is not None:
        update["category_id"] = payload.category_id
    if payload.subcategory_id is not None:
        update["subcategory_id"] = payload.subcategory_id or None
    if payload.complexity_level is not None:
        update["complexity_level"] = level.upper()
    if payload.is_active is not None:
        update["is_active"] = payload.is_active
    update["price"] = price
    update["currency"] = "NGN"

    r = supabase.table("templates").update(update).eq("id", design_id).execute()
    if not r.data:
        raise HTTPException(500, "Could not update design")
    return r.data[0]


@app.post("/api/admin/designs/{design_id}/replace-preview")
async def admin_replace_design_preview(
    design_id: str,
    file: UploadFile = File(...),
    user=Depends(require_role("graphics_admin")),
):
    row = supabase.table("templates").select("id").eq("id", design_id).limit(1).execute().data
    if not row:
        raise HTTPException(404, "Design not found")
    data, ext, content_type = await _read_image(file)
    path = await _replace_storage_image(
        settings.design_preview_bucket,
        f"admin/{design_id}/preview",
        data, ext, content_type
    )
    public_url = f"{settings.supabase_url}/storage/v1/object/public/{settings.design_preview_bucket}/{path}"
    r = supabase.table("templates").update({"preview_image": public_url}).eq("id", design_id).execute()
    if not r.data:
        raise HTTPException(500, "Could not update design preview")
    return r.data[0]


@app.post("/api/admin/designs/{design_id}/replace-original")
async def admin_replace_original_design(
    design_id: str,
    file: UploadFile = File(...),
    user=Depends(require_role("graphics_admin")),
):
    row = supabase.table("templates").select("id,original_design_file").eq("id", design_id).limit(1).execute().data
    if not row:
        raise HTTPException(404, "Design not found")
    data = await file.read()
    if len(data) > 50 * 1024 * 1024:
        raise HTTPException(413, "Original design file is too large (maximum 50 MB)")
    ext = os.path.splitext(file.filename or "")[1].lower()[:10] or ".bin"
    path = f"admin/{design_id}/source{ext}"
    for old in [row[0].get("original_design_file"), f"admin/{design_id}/source.ai", f"admin/{design_id}/source.psd", f"admin/{design_id}/source.cdr", f"admin/{design_id}/source.pdf", f"admin/{design_id}/source.zip"]:
        if old:
            try:
                supabase.storage.from_(settings.original_design_bucket).remove([old])
            except Exception:
                pass
    supabase.storage.from_(settings.original_design_bucket).upload(
        path, data, {"content-type": file.content_type or "application/octet-stream", "upsert": True}
    )
    r = supabase.table("templates").update({"original_design_file": path}).eq("id", design_id).execute()
    if not r.data:
        raise HTTPException(500, "Could not update original design file")
    return r.data[0]


@app.post("/api/admin/designs/{design_id}/toggle")
async def admin_toggle_design(design_id: str, user=Depends(require_role("graphics_admin"))):
    row = supabase.table("templates").select("is_active").eq("id", design_id).limit(1).execute().data
    if not row:
        raise HTTPException(404, "Design not found")
    new_value = not bool(row[0]["is_active"])
    r = supabase.table("templates").update({"is_active": new_value}).eq("id", design_id).execute()
    if not r.data:
        raise HTTPException(500, "Could not change design status")
    return r.data[0]


@app.get("/api/admin/hot-picks")
async def admin_hot_picks(user=Depends(require_role("super_admin"))):
    return supabase.table("hot_picks").select("*").order("display_order").execute().data


@app.post("/api/admin/hot-picks/upload")
async def admin_hot_pick_upload(
    slot: int = Form(...),
    title: str = Form(""),
    description: str = Form(""),
    design_id: str | None = Form(None),
    file: UploadFile | None = File(None),
    user=Depends(require_role("super_admin")),
):
    if slot < 1 or slot > 10:
        raise HTTPException(400, "Hot Pick slot must be between 1 and 10")
    if design_id:
        design = supabase.table("templates").select("id,preview_image,title").eq("id", design_id).limit(1).execute().data
        if not design:
            raise HTTPException(404, "Selected design not found")
        payload = {
            "design_id": design_id,
            "title": title or design[0]["title"],
            "description": description,
            "image_url": design[0]["preview_image"],
            "display_order": slot,
            "is_active": True,
        }
    else:
        if not file:
            raise HTTPException(400, "Choose an image or select an existing design")
        data, ext, content_type = await _read_image(file)
        path = await _replace_storage_image(
            settings.design_preview_bucket,
            f"hot-picks/slot-{slot}",
            data, ext, content_type
        )
        public_url = f"{settings.supabase_url}/storage/v1/object/public/{settings.design_preview_bucket}/{path}"
        payload = {
            "design_id": None,
            "title": title or f"Hot Pick {slot}",
            "description": description,
            "image_url": public_url,
            "display_order": slot,
            "is_active": True,
        }

    existing = supabase.table("hot_picks").select("id").eq("display_order", slot).limit(1).execute().data
    if existing:
        r = supabase.table("hot_picks").update(payload).eq("id", existing[0]["id"]).execute()
    else:
        r = supabase.table("hot_picks").insert(payload).execute()
    if not r.data:
        raise HTTPException(500, "Could not save Hot Pick")
    return r.data[0]


@app.patch("/api/admin/hot-picks/{hot_pick_id}")
async def admin_update_hot_pick(
    hot_pick_id: str,
    payload: AdminHotPickUpdate,
    user=Depends(require_role("super_admin")),
):
    row = supabase.table("hot_picks").select("id").eq("id", hot_pick_id).limit(1).execute().data
    if not row:
        raise HTTPException(404, "Hot Pick not found")
    update = {}
    for key in ("title", "description", "is_active"):
        value = getattr(payload, key)
        if value is not None:
            update[key] = value
    if payload.design_id is not None:
        if payload.design_id == "":
            update["design_id"] = None
        else:
            d = supabase.table("templates").select("id,preview_image").eq("id", payload.design_id).limit(1).execute().data
            if not d:
                raise HTTPException(404, "Selected design not found")
            update["design_id"] = payload.design_id
            update["image_url"] = d[0]["preview_image"]
    if not update:
        return row[0]
    r = supabase.table("hot_picks").update(update).eq("id", hot_pick_id).execute()
    if not r.data:
        raise HTTPException(500, "Could not update Hot Pick")
    return r.data[0]


@app.post("/api/admin/hot-picks/{hot_pick_id}/toggle")
async def admin_toggle_hot_pick(hot_pick_id: str, user=Depends(require_role("super_admin"))):
    row = supabase.table("hot_picks").select("is_active").eq("id", hot_pick_id).limit(1).execute().data
    if not row:
        raise HTTPException(404, "Hot Pick not found")
    r = supabase.table("hot_picks").update({"is_active": not bool(row[0]["is_active"])}).eq("id", hot_pick_id).execute()
    if not r.data:
        raise HTTPException(500, "Could not change Hot Pick status")
    return r.data[0]

@app.get("/api/admin/status")
async def admin_status(user=Depends(require_admin)):
    row = supabase.table("admins").select("user_id,username,email,role").eq("user_id", user["id"]).limit(1).execute().data
    return {"is_admin": True, "admin": row[0] if row else {"user_id": user["id"], "email": user.get("email"), "role": "admin"}}


@app.get("/api/admin/categories")
async def admin_categories(user=Depends(require_role("graphics_admin"))):
    return supabase.table("categories").select("id,name").eq("is_active",True).order("sort_order").execute().data

@app.get("/api/admin/subcategories/{category_id}")
async def admin_subcategories(category_id: str, user=Depends(require_role("graphics_admin"))):
    return supabase.table("subcategories").select("id,name,slug").eq("category_id",category_id).eq("is_active",True).order("sort_order").execute().data


# ============ Affiliate link management ============
class AffiliateLinkCreate(BaseModel):
    title: str = Field(min_length=1, max_length=160)
    url: str = Field(min_length=8, max_length=2000)
    search_terms: list[str] = Field(default_factory=list, max_length=30)
    is_active: bool = True

class AffiliateLinkUpdate(BaseModel):
    title: str | None = Field(default=None, max_length=160)
    url: str | None = Field(default=None, max_length=2000)
    search_terms: list[str] | None = Field(default=None, max_length=30)
    is_active: bool | None = None

def _clean_search_terms(terms):
    cleaned=[]
    for term in terms or []:
        value=str(term).strip()
        if value and value.lower() not in [x.lower() for x in cleaned]: cleaned.append(value[:100])
    return cleaned[:30]

async def _fetch_og_image(url: str) -> str | None:
    """Best-effort Open Graph / twitter:image preview, like a chat link preview."""
    try:
        headers = {
            "User-Agent": "Mozilla/5.0 (compatible; StarlogBot/1.0; +https://starlog.example)",
            "Accept": "text/html,application/xhtml+xml",
        }
        async with httpx.AsyncClient(timeout=8.0, follow_redirects=True, headers=headers) as client:
            r = await client.get(url)
        if r.status_code >= 400 or not r.text:
            return None
        html = r.text[:250000]
        patterns = [
            r'<meta[^>]+property=["\']og:image["\'][^>]+content=["\']([^"\']+)["\']',
            r'<meta[^>]+content=["\']([^"\']+)["\'][^>]+property=["\']og:image["\']',
            r'<meta[^>]+name=["\']twitter:image["\'][^>]+content=["\']([^"\']+)["\']',
            r'<meta[^>]+content=["\']([^"\']+)["\'][^>]+name=["\']twitter:image["\']',
            r'<meta[^>]+property=["\']og:image:url["\'][^>]+content=["\']([^"\']+)["\']',
        ]
        image = None
        for pat in patterns:
            m = re.search(pat, html, flags=re.I)
            if m:
                image = m.group(1).strip()
                break
        if not image:
            return None
        from urllib.parse import urljoin, urlparse
        image = urljoin(url, image)
        parsed = urlparse(image)
        if parsed.scheme not in ("http", "https") or not parsed.netloc:
            return None
        return image[:2000]
    except Exception:
        return None

@app.get("/api/digital-products")
async def public_digital_products():
    """Public Selar-style catalogue of active affiliate products."""
    try:
        rows = (
            supabase.table("affiliate_links")
            .select("id,title,url,image_url,search_terms,created_at")
            .eq("is_active", True)
            .order("created_at", desc=True)
            .limit(200)
            .execute()
            .data
            or []
        )
        return rows
    except Exception:
        return []

@app.get("/api/admin/affiliate-links")
async def admin_affiliate_links(user=Depends(require_role("super_admin"))):
    try:
        return (
            supabase.table("affiliate_links")
            .select("id,title,url,search_terms,is_active,image_url,image_source,created_at,updated_at")
            .order("created_at", desc=True)
            .execute()
            .data
            or []
        )
    except Exception:
        raise HTTPException(503, "Affiliate links table is not installed. Run the latest database migration.")

@app.post("/api/admin/affiliate-links")
async def create_affiliate_link(payload: AffiliateLinkCreate, user=Depends(require_role("super_admin"))):
    from urllib.parse import urlparse
    parsed=urlparse(payload.url.strip())
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        raise HTTPException(400, "Enter a valid http or https affiliate URL")
    og = await _fetch_og_image(payload.url.strip())
    row={
        "title":payload.title.strip(),
        "url":payload.url.strip(),
        "search_terms":_clean_search_terms(payload.search_terms),
        "is_active":payload.is_active,
        "created_by":user["id"],
        "image_url": og or "",
        "image_source": "og" if og else None,
    }
    try:
        result=supabase.table("affiliate_links").insert(row).execute()
        return result.data[0] if result.data else {"created":True, "image_url": og or ""}
    except Exception:
        # Retry without image columns if migration not applied yet
        row.pop("image_url", None)
        row.pop("image_source", None)
        try:
            result=supabase.table("affiliate_links").insert(row).execute()
            data = result.data[0] if result.data else {"created":True}
            if isinstance(data, dict):
                data["image_url"] = og or ""
            return data
        except Exception:
            raise HTTPException(503, "Could not save affiliate link. Check that the database migration has been applied.")

@app.patch("/api/admin/affiliate-links/{link_id}")
async def update_affiliate_link(link_id: str, payload: AffiliateLinkUpdate, user=Depends(require_role("super_admin"))):
    from urllib.parse import urlparse
    changes={}
    if payload.title is not None: changes["title"]=payload.title.strip()
    if payload.url is not None:
        parsed=urlparse(payload.url.strip())
        if parsed.scheme not in ("http", "https") or not parsed.netloc: raise HTTPException(400, "Enter a valid http or https affiliate URL")
        changes["url"]=payload.url.strip()
        og = await _fetch_og_image(payload.url.strip())
        if og:
            changes["image_url"]=og
            changes["image_source"]="og"
    if payload.search_terms is not None: changes["search_terms"]=_clean_search_terms(payload.search_terms)
    if payload.is_active is not None: changes["is_active"]=payload.is_active
    if not changes: raise HTTPException(400, "No changes")
    try:
        result=supabase.table("affiliate_links").update(changes).eq("id",link_id).execute()
        if not result.data: raise HTTPException(404, "Affiliate link not found")
        return result.data[0]
    except HTTPException:
        raise
    except Exception: raise HTTPException(503, "Could not update affiliate link")

@app.delete("/api/admin/affiliate-links/{link_id}")
async def delete_affiliate_link(link_id: str, user=Depends(require_role("super_admin"))):
    try:
        supabase.table("affiliate_links").delete().eq("id",link_id).execute()
        return {"deleted":True}
    except Exception: raise HTTPException(503, "Could not delete affiliate link")

@app.post("/api/admin/affiliate-links/{link_id}/image")
async def upload_affiliate_image(link_id: str, file: UploadFile = File(...), user=Depends(require_role("super_admin"))):
    found = supabase.table("affiliate_links").select("id").eq("id", link_id).limit(1).execute().data or []
    if not found:
        raise HTTPException(404, "Affiliate link not found")
    data, ext, content_type = await _read_image(file)
    path = f"affiliate/{link_id}/product{ext}"
    try:
        supabase.storage.from_(settings.design_preview_bucket).upload(
            path, data, {"content-type": content_type, "upsert": True}
        )
    except Exception:
        # Fallback: try upsert by removing first
        try:
            supabase.storage.from_(settings.design_preview_bucket).remove([path])
        except Exception:
            pass
        supabase.storage.from_(settings.design_preview_bucket).upload(
            path, data, {"content-type": content_type, "upsert": True}
        )
    public_url = f"{settings.supabase_url}/storage/v1/object/public/{settings.design_preview_bucket}/{path}"
    try:
        r = supabase.table("affiliate_links").update({"image_url": public_url, "image_source": "upload"}).eq("id", link_id).execute()
        return r.data[0] if r.data else {"id": link_id, "image_url": public_url}
    except Exception:
        raise HTTPException(503, "Image stored but affiliate_links.image_url column is missing. Run affiliate_and_ads_image_migration.sql")


# ============ Advertisements (Home + Market carousel) ============
@app.get("/api/advertisements")
async def public_advertisements():
    try:
        return (
            supabase.table("advertisements")
            .select("id,title,target_url,image_url,is_active,created_at")
            .eq("is_active", True)
            .order("created_at", desc=True)
            .limit(40)
            .execute()
            .data
            or []
        )
    except Exception:
        return []

@app.get("/api/admin/advertisements")
async def admin_list_advertisements(user=Depends(require_role("super_admin"))):
    try:
        return (
            supabase.table("advertisements")
            .select("id,title,target_url,image_url,is_active,created_at,updated_at")
            .order("created_at", desc=True)
            .execute()
            .data
            or []
        )
    except Exception:
        raise HTTPException(503, "Advertisements table is not installed. Run affiliate_and_ads_image_migration.sql")

@app.post("/api/admin/advertisements")
async def admin_create_advertisement(
    title: str = Form(...),
    target_url: str = Form(...),
    file: UploadFile = File(...),
    user=Depends(require_role("super_admin")),
):
    from urllib.parse import urlparse
    title = title.strip()
    target_url = target_url.strip()
    if not title:
        raise HTTPException(400, "Title is required")
    parsed = urlparse(target_url)
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        raise HTTPException(400, "Enter a valid http or https website URL")
    data, ext, content_type = await _read_image(file)
    ad_id = str(uuid.uuid4())
    path = f"advertisements/{ad_id}/promo{ext}"
    supabase.storage.from_(settings.design_preview_bucket).upload(
        path, data, {"content-type": content_type, "upsert": True}
    )
    public_url = f"{settings.supabase_url}/storage/v1/object/public/{settings.design_preview_bucket}/{path}"
    row = {
        "id": ad_id,
        "title": title[:120],
        "target_url": target_url,
        "image_url": public_url,
        "is_active": True,
        "created_by": user["id"],
    }
    try:
        r = supabase.table("advertisements").insert(row).execute()
        return r.data[0] if r.data else row
    except Exception:
        raise HTTPException(503, "Could not save advertisement. Run affiliate_and_ads_image_migration.sql")

@app.delete("/api/admin/advertisements/{ad_id}")
async def admin_delete_advertisement(ad_id: str, user=Depends(require_role("super_admin"))):
    try:
        supabase.table("advertisements").delete().eq("id", ad_id).execute()
        return {"deleted": True}
    except Exception:
        raise HTTPException(503, "Could not delete advertisement")


@app.post("/api/service-requests")
async def create_service_request(request: Request, user=Depends(current_user)):
    body = await request.json()
    service_type = str(body.get("service_type", "")).strip().lower()
    assigned_role = {"graphics": "graphics_admin", "web": "web_admin", "video": "video_admin", "email": "email_admin"}.get(service_type)
    if not assigned_role:
        raise HTTPException(400, "service_type must be graphics, web, video, or email")
    title = str(body.get("title", "")).strip()[:180]
    description = str(body.get("description", "")).strip()[:10000]
    if not title:
        raise HTTPException(400, "A request title is required")
    request_data = body.get("request_data") or {}
    if not isinstance(request_data, dict):
        raise HTTPException(400, "request_data must be an object")
    row = {"user_id": user["id"], "service_type": service_type, "title": title,
           "description": description, "request_data": request_data,
           "assigned_admin_role": assigned_role, "status": "Pending"}
    result = supabase.table("service_requests").insert(row).execute()
    if not result.data:
        raise HTTPException(500, "Could not create service request")
    return result.data[0]


# Role-routed service request queue. Service type is matched to a backend-controlled role.
_SERVICE_ROLE = {
    "graphics": "graphics_admin",
    "web": "web_admin",
    "video": "video_admin",
    "email": "email_admin",
}

@app.get("/api/admin/assigned-requests")
async def admin_assigned_requests(user=Depends(require_admin)):
    admin_rows = supabase.table("admins").select("role").eq("user_id", user["id"]).limit(1).execute().data or []
    if not admin_rows:
        raise HTTPException(403, "Administrator role not found")
    role = admin_rows[0]["role"]
    query = supabase.table("service_requests").select("*,profiles(full_name,email)").order("created_at", desc=True).limit(300)
    if role != "super_admin":
        query = query.eq("assigned_admin_role", role)
    return query.execute().data or []

@app.patch("/api/admin/assigned-requests/{request_id}")
async def admin_update_assigned_request(request_id: str, request: Request, user=Depends(require_admin)):
    admin_rows = supabase.table("admins").select("role").eq("user_id", user["id"]).limit(1).execute().data or []
    if not admin_rows:
        raise HTTPException(403, "Administrator role not found")
    role = admin_rows[0]["role"]
    body = await request.json()
    status = body.get("status")
    allowed = {"Pending", "In Progress", "Awaiting Customer", "Completed", "Cancelled"}
    if status not in allowed:
        raise HTTPException(400, "Invalid service request status")
    row = supabase.table("service_requests").select("id,assigned_admin_role").eq("id", request_id).limit(1).execute().data or []
    if not row:
        raise HTTPException(404, "Service request not found")
    if role != "super_admin" and row[0]["assigned_admin_role"] != role:
        raise HTTPException(403, "This request is assigned to another administrator role")
    updated = supabase.table("service_requests").update({"status": status}).eq("id", request_id).execute()
    return updated.data[0] if updated.data else {"ok": True}


# Shared customer-support inbox: every verified administrator role can receive and triage customer requests.
@app.get("/api/admin/support/requests")
async def admin_support_requests(user=Depends(require_admin)):
    return supabase.table("contact_messages").select("id,name,email,subject,message,status,admin_reply,replied_by,replied_at,created_at").order("created_at", desc=True).limit(300).execute().data or []

@app.patch("/api/admin/support/requests/{message_id}")
async def admin_support_request_status(message_id: str, request: Request, user=Depends(require_admin)):
    body = await request.json()
    status = body.get("status")
    if status not in {"New", "Read", "Replied", "Closed"}:
        raise HTTPException(400, "Invalid support request status")
    reply = body.get("reply")
    changes = {"status": status}
    if reply is not None:
        reply = str(reply).strip()[:10000]
        if not reply:
            raise HTTPException(400, "Reply cannot be empty")
        changes.update({"admin_reply": reply, "replied_by": user["id"], "replied_at": datetime.now(timezone.utc).isoformat(), "status": "Replied"})
    result = supabase.table("contact_messages").update(changes).eq("id", message_id).execute()
    if not result.data:
        raise HTTPException(404, "Support request not found")
    return result.data[0]

@app.post("/api/admin/support/requests/{message_id}/reply")
async def admin_reply_support_request(message_id: str, request: Request, user=Depends(require_admin)):
    body = await request.json()
    reply = str(body.get("reply", "")).strip()[:10000]
    if not reply:
        raise HTTPException(400, "Reply cannot be empty")
    result = supabase.table("contact_messages").update({
        "admin_reply": reply, "replied_by": user["id"],
        "replied_at": datetime.now(timezone.utc).isoformat(), "status": "Replied"
    }).eq("id", message_id).execute()
    if not result.data:
        raise HTTPException(404, "Support request not found")
    return result.data[0]


# ---------------- Administrator Security Management ----------------
def _require_super_admin(user):
    rows = supabase.table("admins").select("role,is_disabled").eq("user_id", user["id"]).limit(1).execute().data or []
    if not rows or rows[0].get("role") != "super_admin" or rows[0].get("is_disabled"):
        raise HTTPException(403, "Super Admin access required")
    return user

def _security_audit(actor, action, target_email=None, target_user_id=None, details=None):
    supabase.table("admin_audit_logs").insert({
        "actor_user_id": actor.get("id"), "actor_email": actor.get("email"),
        "action": action, "target_user_id": target_user_id,
        "target_email": target_email, "details": details or {}
    }).execute()

@app.get("/api/admin/security/accounts")
async def security_admin_accounts(user=Depends(require_admin)):
    _require_super_admin(user)
    rows = supabase.table("admins").select(
        "user_id,username,email,role,is_disabled,pin_reset_required,disabled_at,created_at,updated_at"
    ).order("created_at").execute()
    return rows.data or []

@app.get("/api/admin/security/sessions")
async def security_admin_sessions(user=Depends(require_admin)):
    _require_super_admin(user)
    rows = supabase.table("admin_security_sessions").select(
        "id,admin_user_id,session_fingerprint,device_label,browser,ip_address,created_at,last_seen_at,revoked_at"
    ).order("created_at", desc=True).limit(300).execute()
    return rows.data or []

@app.post("/api/admin/security/sessions/{session_id}/revoke")
async def security_revoke_session(session_id: str, user=Depends(require_admin)):
    _require_super_admin(user)
    found = supabase.table("admin_security_sessions").select("id,admin_user_id,revoked_at").eq("id",session_id).limit(1).execute().data or []
    if not found: raise HTTPException(404,"Session not found")
    if found[0].get("revoked_at"): return {"ok":True,"message":"Session already revoked"}
    supabase.table("admin_security_sessions").update({
        "revoked_at":datetime.now(timezone.utc).isoformat(),
        "revoked_by":user["id"],"revoke_reason":"Revoked by Super Admin"
    }).eq("id",session_id).execute()
    _security_audit(user,"admin_session_revoked",target_user_id=found[0]["admin_user_id"],details={"session_id":session_id})
    return {"ok":True}

@app.post("/api/admin/security/accounts/{admin_user_id}/pin-reset")
async def security_pin_reset(admin_user_id: str, user=Depends(require_admin)):
    _require_super_admin(user)
    target = supabase.table("admins").select("user_id,email").eq("user_id",admin_user_id).limit(1).execute().data or []
    if not target: raise HTTPException(404,"Administrator not found")
    supabase.table("admins").update({"pin_reset_required":True}).eq("user_id",admin_user_id).execute()
    _security_audit(user,"admin_pin_reset_required",target_user_id=admin_user_id,target_email=target[0]["email"])
    return {"ok":True,"message":"PIN reset required flag set. The administrator must complete the configured secure PIN recovery flow."}

@app.patch("/api/admin/security/accounts/{admin_user_id}/status")
async def security_admin_status(admin_user_id: str, request: Request, user=Depends(require_admin)):
    _require_super_admin(user)
    body = await request.json()
    disabled = body.get("disabled")
    if not isinstance(disabled,bool): raise HTTPException(400,"disabled must be true or false")
    if admin_user_id == user["id"] and disabled: raise HTTPException(400,"You cannot disable your own Super Admin account")
    target = supabase.table("admins").select("user_id,email,role").eq("user_id",admin_user_id).limit(1).execute().data or []
    if not target: raise HTTPException(404,"Administrator not found")
    update = {"is_disabled":disabled,"disabled_at":datetime.now(timezone.utc).isoformat() if disabled else None,
              "disabled_by":user["id"] if disabled else None}
    supabase.table("admins").update(update).eq("user_id",admin_user_id).execute()
    if disabled:
        # Revoke tracked sessions and globally sign out the Supabase user.
        supabase.table("admin_security_sessions").update({
            "revoked_at":datetime.now(timezone.utc).isoformat(),
            "revoked_by":user["id"],"revoke_reason":"Administrator account disabled"
        }).eq("admin_user_id",admin_user_id).is_("revoked_at","null").execute()
        try:
            async with httpx.AsyncClient(timeout=12) as client:
                await client.post(f"{settings.supabase_url}/auth/v1/admin/users/{admin_user_id}/logout",
                    headers={"apikey":settings.supabase_service_role_key,"Authorization":f"Bearer {settings.supabase_service_role_key}"})
        except httpx.HTTPError:
            pass
    _security_audit(user,"admin_account_disabled" if disabled else "admin_account_enabled",
                    target_user_id=admin_user_id,target_email=target[0]["email"])
    return {"ok":True,"is_disabled":disabled}

@app.get("/api/admin/security/login-events")
async def security_login_events(user=Depends(require_admin)):
    _require_super_admin(user)
    rows = supabase.table("admin_login_events").select(
        "id,admin_email,admin_user_id,event_type,ip_address,user_agent,details,created_at"
    ).order("created_at",desc=True).limit(500).execute()
    return rows.data or []

@app.get("/api/admin/security/audit-logs")
async def security_audit_logs(user=Depends(require_admin)):
    _require_super_admin(user)
    rows = supabase.table("admin_audit_logs").select(
        "id,actor_user_id,actor_email,action,target_user_id,target_email,details,created_at"
    ).order("created_at",desc=True).limit(500).execute()
    return rows.data or []

# ---------------- Authenticated persistent customer-support chat ----------------
# Messages are stored in Supabase and clients poll for updates, so conversations
# persist across devices and page reloads rather than living only in the browser.
@app.post("/api/chat/conversations")
async def chat_create_conversation(request: Request, user=Depends(current_user)):
    body = await request.json()
    subject = str(body.get("subject") or "Customer support").strip()[:160]
    first_message = str(body.get("message") or "").strip()[:5000]
    if not first_message: raise HTTPException(400, "Please enter a message")
    try:
        rows = supabase.table("support_conversations").insert({"customer_id":user["id"],"subject":subject,"status":"open","last_message_at":datetime.now(timezone.utc).isoformat()}).execute().data or []
        if not rows: raise HTTPException(500,"Could not create chat")
        conversation=rows[0]
        messages=supabase.table("support_chat_messages").insert({"conversation_id":conversation["id"],"sender_user_id":user["id"],"sender_type":"customer","message":first_message}).execute().data or []
        return {"conversation":conversation,"messages":messages}
    except HTTPException: raise
    except Exception as exc: raise HTTPException(503,"Chat service is not configured. Apply the live support chat migration first.") from exc

@app.get("/api/chat/conversations")
async def chat_customer_conversations(user=Depends(current_user)):
    return supabase.table("support_conversations").select("id,subject,status,created_at,last_message_at").eq("customer_id",user["id"]).order("last_message_at",desc=True).limit(50).execute().data or []

@app.get("/api/chat/conversations/{conversation_id}/messages")
async def chat_customer_messages(conversation_id: str,user=Depends(current_user)):
    owned=supabase.table("support_conversations").select("id").eq("id",conversation_id).eq("customer_id",user["id"]).limit(1).execute().data or []
    if not owned: raise HTTPException(404,"Chat conversation not found")
    return supabase.table("support_chat_messages").select("id,conversation_id,sender_user_id,sender_type,message,created_at").eq("conversation_id",conversation_id).order("created_at").limit(500).execute().data or []

@app.post("/api/chat/conversations/{conversation_id}/messages")
async def chat_customer_send(conversation_id: str,request: Request,user=Depends(current_user)):
    conv=supabase.table("support_conversations").select("id,status").eq("id",conversation_id).eq("customer_id",user["id"]).limit(1).execute().data or []
    if not conv: raise HTTPException(404,"Chat conversation not found")
    if conv[0]["status"]=="closed": raise HTTPException(409,"This chat is closed")
    message=str((await request.json()).get("message") or "").strip()
    if not message or len(message)>5000: raise HTTPException(400,"Message must contain 1–5000 characters")
    rows=supabase.table("support_chat_messages").insert({"conversation_id":conversation_id,"sender_user_id":user["id"],"sender_type":"customer","message":message}).execute().data or []
    supabase.table("support_conversations").update({"last_message_at":datetime.now(timezone.utc).isoformat()}).eq("id",conversation_id).execute()
    return rows[0] if rows else {"ok":True}

@app.get("/api/admin/chat/conversations")
async def admin_chat_conversations(user=Depends(require_admin)):
    return supabase.table("support_conversations").select("id,customer_id,subject,status,created_at,last_message_at,assigned_admin_user_id").order("last_message_at",desc=True).limit(200).execute().data or []

@app.get("/api/admin/chat/conversations/{conversation_id}/messages")
async def admin_chat_messages(conversation_id: str,user=Depends(require_admin)):
    exists=supabase.table("support_conversations").select("id").eq("id",conversation_id).limit(1).execute().data or []
    if not exists: raise HTTPException(404,"Chat conversation not found")
    return supabase.table("support_chat_messages").select("id,conversation_id,sender_user_id,sender_type,message,created_at").eq("conversation_id",conversation_id).order("created_at").limit(500).execute().data or []

@app.post("/api/admin/chat/conversations/{conversation_id}/messages")
async def admin_chat_send(conversation_id: str,request: Request,user=Depends(require_admin)):
    exists=supabase.table("support_conversations").select("id").eq("id",conversation_id).limit(1).execute().data or []
    if not exists: raise HTTPException(404,"Chat conversation not found")
    message=str((await request.json()).get("message") or "").strip()
    if not message or len(message)>5000: raise HTTPException(400,"Message must contain 1–5000 characters")
    rows=supabase.table("support_chat_messages").insert({"conversation_id":conversation_id,"sender_user_id":user["id"],"sender_type":"admin","message":message}).execute().data or []
    supabase.table("support_conversations").update({"last_message_at":datetime.now(timezone.utc).isoformat(),"assigned_admin_user_id":user["id"],"status":"open"}).eq("id",conversation_id).execute()
    return rows[0] if rows else {"ok":True}

@app.patch("/api/admin/chat/conversations/{conversation_id}")
async def admin_chat_update(conversation_id: str,request: Request,user=Depends(require_admin)):
    status=(await request.json()).get("status")
    if status not in {"open","closed"}: raise HTTPException(400,"Invalid chat status")
    rows=supabase.table("support_conversations").update({"status":status}).eq("id",conversation_id).execute().data or []
    if not rows: raise HTTPException(404,"Chat conversation not found")
    return rows[0]
