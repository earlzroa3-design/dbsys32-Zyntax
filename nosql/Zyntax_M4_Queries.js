// Zyntax M4: MongoDB Atlas (mongosh). Connection: mongodb+srv://zyntax:********@cluster0.xxxxx.mongodb.net
use("boarding_house");
const c = db.maintenance_requests;

// 1. insertMany: 15 docs. Some have photos / comments / extra fields (e.g. assigned_to, cost), others don't.
c.insertMany([
 { tenant_id:1, room_id:1, title:"Leaking faucet", category:"Plumbing", priority:"Medium", status:"In Progress",
   photos:["https://example.com/faucet1.jpg"],
   comments:[{ by:"staff", text:"Plumber coming Friday", at:new Date("2026-12-02") }],
   status_history:[{status:"Open",at:new Date("2026-12-01")},{status:"In Progress",at:new Date("2026-12-02")}],
   created_at:new Date("2026-12-01") },
 { tenant_id:2, room_id:2, title:"Broken door lock", category:"Carpentry", priority:"High", status:"Open",
   status_history:[{status:"Open",at:new Date("2026-12-02")}], created_at:new Date("2026-12-02") },
 { tenant_id:3, room_id:3, title:"Flickering light", category:"Electrical", priority:"Low", status:"Resolved", cost:350,
   comments:[{ by:"staff", text:"Bulb replaced", at:new Date("2026-11-20") }],
   status_history:[{status:"Open",at:new Date("2026-11-18")},{status:"Resolved",at:new Date("2026-11-20")}], created_at:new Date("2026-11-18") },
 { tenant_id:4, room_id:4, title:"Aircon not cooling", category:"Appliance", priority:"High", status:"In Progress", assigned_to:"Mang Ben",
   photos:["https://example.com/ac.jpg","https://example.com/ac2.jpg"], status_history:[{status:"Open",at:new Date("2026-11-28")},{status:"In Progress",at:new Date("2026-11-29")}], created_at:new Date("2026-11-28") },
 { tenant_id:5, room_id:5, title:"Clogged sink", category:"Plumbing", priority:"Medium", status:"Resolved", cost:200,
   status_history:[{status:"Open",at:new Date("2026-11-10")},{status:"Resolved",at:new Date("2026-11-11")}], created_at:new Date("2026-11-10") },
 { tenant_id:6, room_id:6, title:"Window cannot close", category:"Carpentry", priority:"Low", status:"Open", created_at:new Date("2026-12-03") },
 { tenant_id:7, room_id:7, title:"No hot water", category:"Plumbing", priority:"High", status:"Open",
   comments:[{ by:"tenant", text:"Since Monday", at:new Date("2026-12-04") }], created_at:new Date("2026-12-04") },
 { tenant_id:8, room_id:8, title:"Ceiling leak", category:"Plumbing", priority:"High", status:"In Progress", photos:["https://example.com/ceiling.jpg"], created_at:new Date("2026-12-01") },
 { tenant_id:9, room_id:9, title:"Wifi router reset", category:"Internet", priority:"Low", status:"Resolved", created_at:new Date("2026-11-25") },
 { tenant_id:10, room_id:10, title:"Broken socket", category:"Electrical", priority:"Medium", status:"Open", created_at:new Date("2026-12-05") },
 { tenant_id:1, room_id:1, title:"Squeaky bed frame", category:"Carpentry", priority:"Low", status:"Resolved", created_at:new Date("2026-10-15") },
 { tenant_id:2, room_id:2, title:"Pest control request", category:"Cleaning", priority:"Medium", status:"Open", created_at:new Date("2026-12-06") },
 { tenant_id:3, room_id:3, title:"Water pressure low", category:"Plumbing", priority:"Medium", status:"In Progress", assigned_to:"Mang Ben", created_at:new Date("2026-12-02") },
 { tenant_id:4, room_id:4, title:"Cracked mirror", category:"Carpentry", priority:"Low", status:"Open", created_at:new Date("2026-12-07") },
 { tenant_id:5, room_id:5, title:"Gate light out", category:"Electrical", priority:"Medium", status:"Resolved", cost:150, created_at:new Date("2026-11-30") }
]);

// 2. find: filter + comparison + logical operator
c.find({ $and:[ { status:{ $ne:"Resolved" } }, { $or:[ { priority:"High" }, { tenant_id:{ $gt:8 } } ] } ] });

// 3. find: embedded array filter (requests that have comments)
c.find({ "comments.by":"staff" });
c.find({ cost:{ $exists:true, $lt:300 } });   // field only some docs have

// 4. sort
c.find({}).sort({ created_at:-1 });

// 5. pagination: page 2, 5 per page
c.find({}).sort({ created_at:-1 }).skip(5).limit(5);

// 6. updateOne: change status + push history and comment
c.updateOne({ tenant_id:2, title:"Broken door lock" },
  { $set:{ status:"In Progress" },
    $push:{ status_history:{ status:"In Progress", at:new Date() }, comments:{ by:"staff", text:"Carpenter scheduled", at:new Date() } } });

// 7. updateMany: raise priority of old open requests
c.updateMany({ status:"Open", created_at:{ $lt:new Date("2026-12-03") } }, { $set:{ priority:"High" } });

// 8. deleteOne
c.deleteOne({ title:"Cracked mirror" });
