-- ============================================================
-- Travelino — Plan Templates hand-seed (Phase 1A)
-- ============================================================
-- A small set of curated, published plans so the home carousel has real data
-- before the AI seeding script (tool/seed_plan_templates.dart) runs. The
-- ai_itinerary JSON mirrors the shape produced by ai_repository.dart. Stoppable
-- timeline events (attraction/viewpoint/hidden_gem/photo_op/hotel) carry lat/lng
-- so adopting a plan materializes real stops.

INSERT INTO public.plan_templates
  (title, summary, hub_name, hub_lat, hub_lng, region,
   start_location_name, start_lat, start_lng,
   end_location_name, end_lat, end_lng,
   duration_days, distance_km, currency, tags, cover_image_url,
   source, status, sort_order, ai_itinerary)
VALUES
(
  'Mumbai to Lonavala Weekend',
  'A classic monsoon escape into the Western Ghats — caves, viewpoints and chikki.',
  'Mumbai', 19.0760, 72.8777, 'IN',
  'Mumbai, Maharashtra', 19.0760, 72.8777,
  'Lonavala, Maharashtra', 18.7546, 73.4062,
  2, 83, 'INR',
  ARRAY['weekend', 'hill-station', 'monsoon'],
  'https://images.unsplash.com/photo-1599661046289-e31897846e41?w=800',
  'editorial', 'published', 100,
  '{
    "route_label": "Mumbai to Lonavala Weekend",
    "route_summary": "An easy two-day drive into the Ghats with caves, dams and misty viewpoints.",
    "total_distance_km": 83,
    "total_driving_hours": 2.5,
    "total_trip_hours": 20,
    "fuel_cost_estimate": 900,
    "total_cost_estimate": 5200,
    "recommended_days": 2,
    "timeline": [
      {"day":1,"time":"08:00","end_time":"08:00","title":"Depart Mumbai","subtitle":"Start of the journey","type":"depart","duration_minutes":0,"lat":19.0760,"lng":72.8777,"is_hidden_gem":false},
      {"day":1,"time":"10:30","end_time":"11:30","title":"Karla Caves","subtitle":"Ancient rock-cut Buddhist caves","type":"attraction","duration_minutes":60,"cost_estimate":300,"lat":18.7836,"lng":73.4709,"tip":"Climb early to beat the crowd","is_hidden_gem":false},
      {"day":1,"time":"13:00","end_time":"14:00","title":"Lunch in Lonavala","subtitle":"Local Maharashtrian thali","type":"lunch","duration_minutes":60,"cost_estimate":600,"is_hidden_gem":false},
      {"day":1,"time":"15:30","end_time":"16:30","title":"Tiger Point","subtitle":"Sweeping valley viewpoint","type":"viewpoint","duration_minutes":60,"cost_estimate":0,"lat":18.6986,"lng":73.3441,"is_hidden_gem":false},
      {"day":1,"time":"18:00","end_time":"18:00","title":"Check in to hotel","subtitle":"Overnight in Lonavala","type":"hotel","duration_minutes":0,"cost_estimate":2500,"lat":18.7546,"lng":73.4062,"is_hidden_gem":false},
      {"day":2,"time":"09:00","end_time":"10:00","title":"Bhushi Dam","subtitle":"Step waterfall, best in monsoon","type":"attraction","duration_minutes":60,"cost_estimate":0,"lat":18.7218,"lng":73.3949,"is_hidden_gem":false},
      {"day":2,"time":"11:00","end_time":"12:00","title":"Lions Point","subtitle":"Misty cliffside panorama","type":"viewpoint","duration_minutes":60,"cost_estimate":0,"lat":18.7000,"lng":73.3460,"is_hidden_gem":true},
      {"day":2,"time":"14:00","end_time":"14:00","title":"Arrive back","subtitle":"Return to Mumbai","type":"arrive","duration_minutes":0,"lat":19.0760,"lng":72.8777,"is_hidden_gem":false}
    ],
    "budget_breakdown": {"fuel":900,"food":1200,"entry_fees":300,"tolls":300,"total":5200},
    "pros_cons": {"pros":["Short, scenic drive","Great in monsoon","Family friendly"],"cons":["Crowded on weekends","Slippery trails when wet"]},
    "warnings": ["Roads near viewpoints get slippery in heavy rain","Carry cash for entry fees and parking"],
    "pro_tips": ["Leave Mumbai before 8am to avoid expressway traffic","Try local chikki on the way back","Lions Point is best at sunset"]
  }'::jsonb
),
(
  'Bengaluru to Coorg Coffee Trail',
  'Three days of coffee estates, waterfalls and hilltop sunsets in the Scotland of India.',
  'Bengaluru', 12.9716, 77.5946, 'IN',
  'Bengaluru, Karnataka', 12.9716, 77.5946,
  'Madikeri, Karnataka', 12.4244, 75.7382,
  3, 265, 'INR',
  ARRAY['long-weekend', 'hill-station', 'coffee'],
  'https://images.unsplash.com/photo-1605557202138-097c1d8a3a92?w=800',
  'editorial', 'published', 90,
  '{
    "route_label": "Bengaluru to Coorg Coffee Trail",
    "route_summary": "A relaxed three-day loop through Coorg coffee country, waterfalls and viewpoints.",
    "total_distance_km": 265,
    "total_driving_hours": 5.5,
    "total_trip_hours": 60,
    "fuel_cost_estimate": 2400,
    "total_cost_estimate": 11000,
    "recommended_days": 3,
    "timeline": [
      {"day":1,"time":"07:00","end_time":"07:00","title":"Depart Bengaluru","subtitle":"Start of the journey","type":"depart","duration_minutes":0,"lat":12.9716,"lng":77.5946,"is_hidden_gem":false},
      {"day":1,"time":"13:00","end_time":"14:00","title":"Lunch in Madikeri","subtitle":"Coorg pandi curry","type":"lunch","duration_minutes":60,"cost_estimate":700,"is_hidden_gem":false},
      {"day":1,"time":"16:00","end_time":"17:00","title":"Raja''s Seat","subtitle":"Sunset garden viewpoint","type":"viewpoint","duration_minutes":60,"cost_estimate":50,"lat":12.4181,"lng":75.7290,"is_hidden_gem":false},
      {"day":1,"time":"18:30","end_time":"18:30","title":"Check in to homestay","subtitle":"Overnight on a coffee estate","type":"hotel","duration_minutes":0,"cost_estimate":3500,"lat":12.4244,"lng":75.7382,"is_hidden_gem":false},
      {"day":2,"time":"09:30","end_time":"10:30","title":"Abbey Falls","subtitle":"Waterfall amid coffee and spice plantations","type":"attraction","duration_minutes":60,"cost_estimate":100,"lat":12.4527,"lng":75.7167,"is_hidden_gem":false},
      {"day":2,"time":"12:30","end_time":"14:00","title":"Dubare Elephant Camp","subtitle":"Riverside elephant interaction","type":"attraction","duration_minutes":90,"cost_estimate":400,"lat":12.3500,"lng":75.9667,"is_hidden_gem":false},
      {"day":2,"time":"16:30","end_time":"17:30","title":"Mandalpatti Peak","subtitle":"Offbeat jeep-trail viewpoint","type":"viewpoint","duration_minutes":60,"cost_estimate":600,"lat":12.4030,"lng":75.6420,"is_hidden_gem":true},
      {"day":3,"time":"10:00","end_time":"11:00","title":"Namdroling Monastery","subtitle":"Golden Temple at Bylakuppe","type":"attraction","duration_minutes":60,"cost_estimate":0,"lat":12.4220,"lng":76.0090,"is_hidden_gem":false},
      {"day":3,"time":"13:00","end_time":"13:00","title":"Drive back to Bengaluru","subtitle":"Return journey","type":"arrive","duration_minutes":0,"lat":12.9716,"lng":77.5946,"is_hidden_gem":false}
    ],
    "budget_breakdown": {"fuel":2400,"food":2500,"entry_fees":1150,"tolls":450,"total":11000},
    "pros_cons": {"pros":["Lush coffee country","Cool weather year round","Great homestays"],"cons":["Winding ghat roads","Limited mobile signal in estates"]},
    "warnings": ["Ghat roads are tight after dark, avoid night driving","Mandalpatti needs a local jeep, private cars are restricted"],
    "pro_tips": ["Buy fresh coffee straight from an estate","Carry layers, evenings get cold","Start the Bylakuppe leg early to avoid afternoon heat"]
  }'::jsonb
);
