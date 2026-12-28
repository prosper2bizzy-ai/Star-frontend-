
document.addEventListener("DOMContentLoaded",async function(){
  try{
    var user=await sbUser();
    if(!user){location.href="login.html?next=admin.html";return;}
    var me=await apiFetch("/api/admin/status");
    var role=(me.admin&&me.admin.role)||"";
    document.getElementById("adminIdentity").textContent="Backend authority: "+role.toUpperCase()+" · "+(me.admin.email||user.email||"");
    var isSuper=role==="super_admin", isGraphics=role==="graphics_admin";
    ["graphicsUploadSection","graphicsManageSection"].forEach(id=>document.getElementById(id).hidden=!(isSuper||isGraphics));
    ["hotPicksSection","affiliateSection","financeSection"].forEach(id=>document.getElementById(id).hidden=!isSuper);
    if(isSuper||isGraphics){
      var cats=await apiFetch("/api/admin/categories");
      document.getElementById("category").innerHTML=cats.map(c=>'<option value="'+c.id+'">'+c.name+'</option>').join("");
      await loadSubcategories(); document.getElementById("category").onchange=loadSubcategories;
      await refreshDesigns();
    }
    if(isSuper){await refreshHotPicks();await refreshOther();await refreshAffiliateLinks();document.getElementById("adminSecurity").hidden=false;await refreshSecurity();}
    await refreshAssignedRequests(); await refreshSupportInbox();
  }catch(e){
    document.getElementById("adminIdentity").textContent=e.message||"Admin access denied.";
    toast(e.message||"Admin access denied.","error");
  }

  async function loadSubcategories(){
    var id=document.getElementById("category").value;
    if(!id)return;
    var rows=await apiFetch("/api/admin/subcategories/"+id);
    document.getElementById("subcategory").innerHTML='<option value="">None</option>'+rows.map(s=>'<option value="'+s.id+'">'+s.name+'</option>').join("");
  }

  document.getElementById("upload").onsubmit=async function(e){
    e.preventDefault();
    var btn=document.getElementById("uploadBtn"), file=document.getElementById("designFile").files[0], original=document.getElementById("originalFile").files[0];
    if(!file)return;
    var fd=new FormData();
    fd.append("category_id",document.getElementById("category").value);
    fd.append("subcategory_id",document.getElementById("subcategory").value);
    fd.append("title",document.getElementById("title").value.trim());
    fd.append("description",document.getElementById("description").value.trim());
    fd.append("complexity_level",document.getElementById("level").value);
    fd.append("file",file); if(original)fd.append("original_file",original);
    btn.disabled=true;
    try{
      await apiMultipart("/api/admin/designs/upload",fd);
      toast("Design uploaded.","success"); this.reset(); await loadSubcategories(); await refreshDesigns();
    }catch(err){toast(err.message||"Upload failed.","error")} finally{btn.disabled=false;}
  };

  async function apiMultipart(path,form){
    var session=(await SB.auth.getSession()).data.session;
    if(!session)throw new Error("Please sign in again.");
    var r=await fetch(STARLOG_API+path,{method:"POST",headers:{Authorization:"Bearer "+session.access_token},body:form});
    var b=await r.json().catch(()=>({}));
    if(!r.ok)throw new Error(b.detail||b.message||"Request failed");
    return b;
  }

  async function refreshDesigns(){
    var rows=await apiFetch("/api/admin/designs");
    var host=document.getElementById("designs");
    if(!rows.length){host.innerHTML='<p class="muted small">No designs yet.</p>';return;}
    host.innerHTML='<div style="overflow:auto"><table class="admin-table"><thead><tr><th>Preview</th><th>Design</th><th>Category</th><th>Level</th><th>Status</th><th>Actions</th></tr></thead><tbody>'+
      rows.map(d=>{
        var cat=d.categories&&d.categories.name||"", sub=d.subcategories&&d.subcategories.name||"";
        return '<tr><td><img src="'+(d.preview_image||"")+'"></td><td><b>'+esc(d.title)+'</b><div class="muted small">'+esc(d.description||"")+'</div></td><td>'+esc(cat)+(sub?'<div class="muted small">'+esc(sub)+'</div>':"")+'</td><td>'+esc(d.complexity_level)+'</td><td><span class="status '+(d.is_active?"":"off")+'">'+(d.is_active?"Active":"Inactive")+'</span></td><td><div class="admin-actions"><button class="btn btn-sm" data-edit="'+d.id+'">Edit</button><button class="btn btn-sm" data-replace="'+d.id+'">Replace preview</button><button class="btn btn-sm" data-original="'+d.id+'">Replace source</button><button class="btn btn-sm" data-toggle="'+d.id+'">'+(d.is_active?"Deactivate":"Reactivate")+'</button></div></td></tr>';
      }).join("")+'</tbody></table></div>';
    host.querySelectorAll("[data-toggle]").forEach(b=>b.onclick=async()=>{try{await apiFetch("/api/admin/designs/"+b.dataset.toggle+"/toggle",{method:"POST"});toast("Design status updated.","success");await refreshDesigns();}catch(e){toast(e.message,"error")}});
    host.querySelectorAll("[data-replace]").forEach(b=>b.onclick=async()=>{var f=await chooseFile("Choose replacement preview image");if(!f)return;var fd=new FormData();fd.append("file",f);try{await apiMultipart("/api/admin/designs/"+b.dataset.replace+"/replace-preview",fd);toast("Preview replaced.","success");await refreshDesigns();}catch(e){toast(e.message,"error")}});
    host.querySelectorAll("[data-original]").forEach(b=>b.onclick=async()=>{var f=await chooseFile("Choose replacement source file",false);if(!f)return;var fd=new FormData();fd.append("file",f);try{await apiMultipart("/api/admin/designs/"+b.dataset.original+"/replace-original",fd);toast("Source file replaced.","success");}catch(e){toast(e.message,"error")}});
    host.querySelectorAll("[data-edit]").forEach(b=>b.onclick=async()=>{var d=rows.find(x=>x.id===b.dataset.edit);if(!d)return;var title=prompt("Design title:",d.title)||d.title;var desc=prompt("Description:",d.description||"");try{await apiFetch("/api/admin/designs/"+d.id,{method:"PATCH",body:JSON.stringify({title:title,description:desc})});toast("Design updated.","success");await refreshDesigns();}catch(e){toast(e.message,"error")}});
  }

  async function refreshHotPicks(){
    var rows=await apiFetch("/api/admin/hot-picks"), designs=await apiFetch("/api/admin/designs");
    var host=document.getElementById("hotPickSlots");
    host.innerHTML=Array.from({length:10},(_,i)=>{
      var d=rows.find(x=>x.display_order===i+1)||{display_order:i+1,title:"",description:"",is_active:true,image_url:"",id:""};
      return '<div class="admin-card"><b>Hot Pick '+(i+1)+'</b>'+(d.image_url?'<img class="preview" src="'+d.image_url+'">':"")+
      '<div class="field"><label class="label">Use existing design</label><select class="select" id="hpDesign'+(i+1)+'"><option value="">Use separate image</option>'+designs.map(x=>'<option value="'+x.id+'" '+(d.design_id===x.id?"selected":"")+'>'+esc(x.title)+'</option>').join("")+'</select></div>'+
      '<input class="input mt-1" id="hpFile'+(i+1)+'" type="file" accept="image/png,image/jpeg">'+
      '<input class="input mt-1" id="hpTitle'+(i+1)+'" value="'+escAttr(d.title||"")+'" placeholder="Slide title">'+
      '<textarea class="textarea mt-1" id="hpDesc'+(i+1)+'" placeholder="Short description">'+esc(d.description||"")+'</textarea>'+
      '<div class="admin-actions mt-1"><button class="btn btn-primary btn-sm" data-hpsave="'+(i+1)+'">Save / replace</button>'+(d.id?'<button class="btn btn-sm" data-hptoggle="'+d.id+'">'+(d.is_active?"Hide":"Show")+'</button>':"")+'</div></div>';
    }).join("");
    host.querySelectorAll("[data-hpsave]").forEach(b=>b.onclick=async()=>{
      var slot=b.dataset.hpsave,file=document.getElementById("hpFile"+slot).files[0],design=document.getElementById("hpDesign"+slot).value;
      var fd=new FormData();fd.append("slot",slot);fd.append("title",document.getElementById("hpTitle"+slot).value.trim());fd.append("description",document.getElementById("hpDesc"+slot).value.trim());
      if(design)fd.append("design_id",design); else if(file)fd.append("file",file); else {toast("Select an existing design or choose an image.","error");return;}
      b.disabled=true;try{await apiMultipart("/api/admin/hot-picks/upload",fd);toast("Hot Pick "+slot+" saved.","success");await refreshHotPicks();}catch(e){toast(e.message,"error")}finally{b.disabled=false;}
    });
    host.querySelectorAll("[data-hptoggle]").forEach(b=>b.onclick=async()=>{try{await apiFetch("/api/admin/hot-picks/"+b.dataset.hptoggle+"/toggle",{method:"POST"});toast("Hot Pick visibility updated.","success");await refreshHotPicks();}catch(e){toast(e.message,"error")}});
  }

  async function refreshOther(){
    var ps=await apiFetch("/api/admin/payments"),rs=await apiFetch("/api/admin/custom-requests"),po=await apiFetch("/api/admin/payouts");
    document.getElementById("payments").innerHTML=ps.filter(p=>p.payment_method==="bank_transfer"&&p.payment_status==="Pending").map(p=>'<div class="surface"><p class="bold">#'+p.order_id.slice(0,8).toUpperCase()+'</p><p class="muted small">'+(p.profiles?p.profiles.full_name:"")+' · '+formatNaira(p.amount)+'</p><button class="btn btn-primary btn-sm mt-1" data-pay="'+p.id+'">Verify bank transfer</button></div>').join("")||'<p class="muted small">No pending bank transfers.</p>';
    document.querySelectorAll("[data-pay]").forEach(b=>b.onclick=async()=>{try{await apiFetch("/api/admin/payments/"+b.dataset.pay+"/verify",{method:"POST"});toast("Payment verified.","success");await refreshOther()}catch(e){toast(e.message,"error")}});
    document.getElementById("requests").innerHTML=rs.map(r=>'<div class="surface"><p class="bold">#'+r.order_id.slice(0,8).toUpperCase()+' · '+r.status+'</p><p class="muted small">'+(r.profiles?r.profiles.full_name:"")+' — '+esc(r.instructions||"")+'</p><select class="select mt-1" data-req="'+r.id+'"><option>Pending</option><option>Reviewing</option><option>In Progress</option><option>Completed</option><option>Cancelled</option></select></div>').join("")||'<p class="muted small">No customization requests.</p>';
    document.querySelectorAll("[data-req]").forEach(sel=>{var row=rs.find(r=>r.id===sel.dataset.req);sel.value=row.status;sel.onchange=async()=>{try{await apiFetch("/api/admin/custom-requests/"+sel.dataset.req,{method:"PATCH",body:JSON.stringify({status:sel.value})});toast("Request status updated.","success")}catch(e){toast(e.message,"error")}}});
    document.getElementById("payouts").innerHTML=po.map(p=>'<div class="surface"><p class="bold">'+(p.profiles?p.profiles.full_name:"")+' · '+formatNaira(p.amount)+' · '+p.status+'</p><p class="muted small">'+p.bank_name+' · '+p.account_number+' · '+p.account_name+'</p><button class="btn btn-gold btn-sm mt-1" data-payout="'+p.id+'">Process</button></div>').join("")||'<p class="muted small">No payout requests.</p>';
    document.querySelectorAll("[data-payout]").forEach(b=>b.onclick=async()=>{try{await apiFetch("/api/admin/payouts/"+b.dataset.payout+"/process",{method:"POST"});toast("Payout processing started.","success");await refreshOther()}catch(e){toast(e.message,"error")}});
  }

  async function refreshAffiliateLinks(){
    var host=document.getElementById("affiliateLinks");
    try{var rows=await apiFetch("/api/admin/affiliate-links");
      host.innerHTML=rows.length?'<div style="overflow:auto"><table class="admin-table"><thead><tr><th>Title</th><th>URL</th><th>Search terms</th><th>Status</th><th></th></tr></thead><tbody>'+rows.map(r=>'<tr><td>'+esc(r.title)+'</td><td><a href="'+escAttr(r.url)+'" target="_blank" rel="noopener">Open link</a></td><td>'+esc((r.search_terms||[]).join(', '))+'</td><td>'+(r.is_active?'Active':'Inactive')+'</td><td><div class="admin-actions"><button class="btn btn-sm" data-aff-edit="'+r.id+'">Edit</button><button class="btn btn-sm" data-aff-delete="'+r.id+'">Delete</button></div></td></tr>').join('')+'</tbody></table></div>':'<p class="muted small">No affiliate links added yet.</p>';
      host.querySelectorAll('[data-aff-edit]').forEach(b=>b.onclick=async()=>{var r=rows.find(x=>x.id===b.dataset.affEdit);var title=prompt('Link title:',r.title);if(title===null)return;var url=prompt('Affiliate URL:',r.url);if(url===null)return;var terms=prompt('Search terms separated by commas:',(r.search_terms||[]).join(', '));if(terms===null)return;try{await apiFetch('/api/admin/affiliate-links/'+r.id,{method:'PATCH',body:JSON.stringify({title:title,url:url,search_terms:terms.split(',').map(x=>x.trim()).filter(Boolean)})});toast('Affiliate link updated.','success');await refreshAffiliateLinks();}catch(e){toast(e.message,'error')}});
      host.querySelectorAll('[data-aff-delete]').forEach(b=>b.onclick=async()=>{if(!confirm('Delete this affiliate link?'))return;try{await apiFetch('/api/admin/affiliate-links/'+b.dataset.affDelete,{method:'DELETE'});toast('Affiliate link deleted.','success');await refreshAffiliateLinks();}catch(e){toast(e.message,'error')}});
    }catch(e){host.textContent=e.message||'Could not load affiliate links.';}
  }
  document.getElementById('affiliateForm').onsubmit=async function(e){e.preventDefault();var btn=document.getElementById('affiliateSave');btn.disabled=true;try{var terms=document.getElementById('affiliateTerms').value.split(',').map(x=>x.trim()).filter(Boolean);await apiFetch('/api/admin/affiliate-links',{method:'POST',body:JSON.stringify({title:document.getElementById('affiliateTitle').value.trim(),url:document.getElementById('affiliateUrl').value.trim(),search_terms:terms,is_active:true})});this.reset();toast('Affiliate link added.','success');await refreshAffiliateLinks();}catch(err){toast(err.message||'Could not save affiliate link.','error')}finally{btn.disabled=false;}};

  document.getElementById("securityRefresh").onclick=refreshSecurity;
  async function refreshSecurity(){
    try{
      var [accounts,sessions,events,audit]=await Promise.all([
        apiFetch("/api/admin/security/accounts"),apiFetch("/api/admin/security/sessions"),
        apiFetch("/api/admin/security/login-events"),apiFetch("/api/admin/security/audit-logs")
      ]);
      document.getElementById("securityAccounts").innerHTML=accounts.length?'<div style="overflow:auto"><table class="admin-table"><thead><tr><th>Email</th><th>Role</th><th>Status</th><th>PIN</th><th>Actions</th></tr></thead><tbody>'+accounts.map(a=>'<tr><td>'+esc(a.email)+'</td><td>'+esc(a.role)+'</td><td>'+(a.is_disabled?'Disabled':'Active')+'</td><td>'+(a.pin_reset_required?'Reset required':'Set')+'</td><td><div class="admin-actions"><button class="btn btn-sm" data-pin="'+a.user_id+'">Require PIN reset</button><button class="btn btn-sm" data-disable="'+a.user_id+'" data-state="'+a.is_disabled+'">'+(a.is_disabled?'Reactivate':'Disable')+'</button></div></td></tr>').join('')+'</tbody></table></div>':'<p class="muted small">No administrator accounts found.</p>';
      document.getElementById("securitySessions").innerHTML=sessions.length?'<div style="overflow:auto"><table class="admin-table"><thead><tr><th>Admin user</th><th>Device</th><th>IP</th><th>Last seen</th><th>Status</th><th></th></tr></thead><tbody>'+sessions.map(x=>'<tr><td>'+esc(x.admin_user_id)+'</td><td>'+esc(x.device_label||x.browser||'Not recorded')+'</td><td>'+esc(x.ip_address||'—')+'</td><td>'+esc(x.last_seen_at||'—')+'</td><td>'+(x.revoked_at?'Revoked':'Active')+'</td><td>'+(x.revoked_at?'':'<button class="btn btn-sm" data-revoke="'+x.id+'">Revoke</button>')+'</td></tr>').join('')+'</tbody></table></div>':'<p class="muted small">No tracked administrator sessions. Existing Supabase sessions are not retroactively listed.</p>';
      document.getElementById("securityLogins").innerHTML=events.length?'<div style="overflow:auto"><table class="admin-table"><thead><tr><th>Date</th><th>Email</th><th>Event</th><th>IP</th></tr></thead><tbody>'+events.map(x=>'<tr><td>'+esc(x.created_at)+'</td><td>'+esc(x.admin_email)+'</td><td>'+esc(x.event_type)+'</td><td>'+esc(x.ip_address||'—')+'</td></tr>').join('')+'</tbody></table></div>':'<p class="muted small">No login events recorded yet. Login/OTP handlers must write events to this log.</p>';
      document.getElementById("securityAudit").innerHTML=audit.length?'<div style="overflow:auto"><table class="admin-table"><thead><tr><th>Date</th><th>Actor</th><th>Action</th><th>Target</th></tr></thead><tbody>'+audit.map(x=>'<tr><td>'+esc(x.created_at)+'</td><td>'+esc(x.actor_email||x.actor_user_id||'—')+'</td><td>'+esc(x.action)+'</td><td>'+esc(x.target_email||x.target_user_id||'—')+'</td></tr>').join('')+'</tbody></table></div>':'<p class="muted small">No administrator actions recorded yet.</p>';
      document.querySelectorAll('[data-pin]').forEach(b=>b.onclick=async()=>{if(!confirm('Require a secure PIN reset for this administrator?'))return;try{await apiFetch('/api/admin/security/accounts/'+b.dataset.pin+'/pin-reset',{method:'POST'});toast('PIN reset requirement saved.','success');await refreshSecurity();}catch(e){toast(e.message,'error')}});
      document.querySelectorAll('[data-disable]').forEach(b=>b.onclick=async()=>{var disabled=b.dataset.state!=='true';if(!confirm(disabled?'Disable this administrator and revoke sessions?':'Reactivate this administrator?'))return;try{await apiFetch('/api/admin/security/accounts/'+b.dataset.disable+'/status',{method:'PATCH',body:JSON.stringify({disabled:disabled})});toast('Administrator status updated.','success');await refreshSecurity();}catch(e){toast(e.message,'error')}});
      document.querySelectorAll('[data-revoke]').forEach(b=>b.onclick=async()=>{if(!confirm('Revoke this tracked session?'))return;try{await apiFetch('/api/admin/security/sessions/'+b.dataset.revoke+'/revoke',{method:'POST'});toast('Session revoked.','success');await refreshSecurity();}catch(e){toast(e.message,'error')}});
    }catch(e){document.getElementById("securityAccounts").textContent=e.message||"Security data unavailable.";}
  }
  async function refreshAll(){
    var status=await apiFetch("/api/admin/status"), role=status.admin.role;
    if(role==="super_admin"||role==="graphics_admin") await refreshDesigns();
    if(role==="super_admin"){await refreshHotPicks();await refreshOther();await refreshAffiliateLinks();}
    await refreshAssignedRequests(); await refreshSupportInbox(); initReveal();
  }
  async function refreshAssignedRequests(){
    var host=document.getElementById("assignedRequests");
    try{var rows=await apiFetch("/api/admin/assigned-requests");
      host.innerHTML=rows.length?'<div style="overflow:auto"><table class="admin-table"><thead><tr><th>Service</th><th>Customer</th><th>Request</th><th>Status</th><th>Update</th></tr></thead><tbody>'+rows.map(r=>'<tr><td>'+esc(r.service_type)+'</td><td>'+esc((r.profiles&&r.profiles.email)||r.user_id)+'</td><td><b>'+esc(r.title)+'</b><div class="muted small">'+esc(r.description||"")+'</div></td><td>'+esc(r.status)+'</td><td><select class="select" data-service-status="'+r.id+'"><option>Pending</option><option>In Progress</option><option>Awaiting Customer</option><option>Completed</option><option>Cancelled</option></select></td></tr>').join('')+'</tbody></table></div>':'<p class="muted small">No service requests assigned yet.</p>';
      host.querySelectorAll('[data-service-status]').forEach(sel=>{var r=rows.find(x=>x.id===sel.dataset.serviceStatus);sel.value=r.status;sel.onchange=async()=>{try{await apiFetch('/api/admin/assigned-requests/'+r.id,{method:'PATCH',body:JSON.stringify({status:sel.value})});toast('Request status updated.','success');}catch(e){toast(e.message,'error');sel.value=r.status;}}});
    }catch(e){host.textContent=e.message||'Could not load assigned requests.';}
  }
  async function refreshSupportInbox(){
    var host=document.getElementById('supportInbox');
    try{var rows=await apiFetch('/api/admin/support/requests');host.innerHTML=rows.length?'<div style="overflow:auto"><table class="admin-table"><thead><tr><th>Customer</th><th>Subject / Message</th><th>Date</th><th>Status</th><th>Reply</th></tr></thead><tbody>'+rows.map(r=>'<tr><td>'+esc(r.name)+'<div class="muted small">'+esc(r.email)+'</div></td><td><b>'+esc(r.subject||'Support request')+'</b><div>'+esc(r.message)+'</div>'+(r.admin_reply?'<div class="muted small"><b>Last reply:</b> '+esc(r.admin_reply)+'</div>':'')+'</td><td>'+esc(r.created_at)+'</td><td><select class="select" data-support-status="'+r.id+'"><option>New</option><option>Read</option><option>Replied</option><option>Closed</option></select></td><td><button class="btn btn-sm" data-support-reply="'+r.id+'">Reply</button></td></tr>').join('')+'</tbody></table></div>':'<p class="muted small">No customer support requests yet.</p>';
      host.querySelectorAll('[data-support-status]').forEach(sel=>{var r=rows.find(x=>x.id===sel.dataset.supportStatus);sel.value=r.status;sel.onchange=async()=>{try{await apiFetch('/api/admin/support/requests/'+r.id,{method:'PATCH',body:JSON.stringify({status:sel.value})});toast('Support request updated.','success');}catch(e){toast(e.message,'error');sel.value=r.status;}}});
      host.querySelectorAll('[data-support-reply]').forEach(btn=>{btn.onclick=async()=>{var r=rows.find(x=>x.id===btn.dataset.supportReply);var reply=prompt('Reply to '+r.email+':');if(reply===null||!reply.trim())return;try{await apiFetch('/api/admin/support/requests/'+r.id+'/reply',{method:'POST',body:JSON.stringify({reply:reply})});toast('Reply saved.','success');await refreshSupportInbox();}catch(e){toast(e.message,'error');}}});
    }catch(e){host.textContent=e.message||'Could not load support inbox.';}
  }
  function esc(v){return String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));}
  function escAttr(v){return esc(v).replace(/`/g,"&#96;");}
  function chooseFile(label,image=true){return new Promise(resolve=>{var i=document.createElement("input");i.type="file";if(image)i.accept="image/png,image/jpeg";i.onchange=()=>resolve(i.files[0]||null);i.click();});}
});
