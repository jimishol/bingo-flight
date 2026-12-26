# FlightGear "Route Leader" Add-on
# Identifier: com.cholidis.flightgear.route-leader

var ADDON_ID  = "com.cholidis.flightgear.route-leader";
var BASE_PROP = "/addons/by-id/" ~ ADDON_ID;

var M_PER_NM   = 1852.0;
var FT_PER_M   = 3.280839895;
var DEG_TO_RAD = math.pi / 180.0;
var RAD_TO_DEG = 180.0 / math.pi;

var clamp = func(v, lo, hi) {
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
};

var norm_deg = func(a) {
    while (a > 180.0) a -= 360.0;
    while (a <= -180.0) a += 360.0;
    return a;
};

var course_delta = func(from_deg, to_deg) {
    return norm_deg(to_deg - from_deg);
};

var non_empty_str = func(v) {
    return (v != nil and size(v) > 0) ? v : nil;
};

var safe_lat = func(leg) {
    if (leg == nil) return nil;
    var e = [];
    var v = call(func { return leg.lat; }, nil, e);
    return size(e) ? nil : v;
};

var safe_lon = func(leg) {
    if (leg == nil) return nil;
    var e = [];
    var v = call(func { return leg.lon; }, nil, e);
    return size(e) ? nil : v;
};

var safe_id = func(leg) {
    if (leg == nil) return nil;
    var e = [];
    var v = call(func { return leg.id; }, nil, e);
    return size(e) ? nil : v;
};

var safe_leg_path = func(leg) {
    if (leg == nil) return nil;
    var e = [];
    var v = call(func { return leg.path(); }, nil, e);
    return size(e) ? nil : v;
};

var get_leg_alt_ft = func(leg) {
    if (leg == nil) return nil;
    var e = [];
    var alt = call(func { return leg.alt_cstr; }, nil, e);
    if (size(e) or alt == nil or alt <= 0) return nil;
    return alt;
};

var ground_elev_ft = func(lat, lon) {
    if (lat == nil or lon == nil) return nil;
    var e = [];
    var info = call(func { return geodinfo(lat, lon); }, nil, e);
    if (size(e) or info == nil or typeof(info) != "vector" or size(info) < 1) return nil;
    if (info[0] == nil) return nil;
    return info[0] * FT_PER_M;
};

var to_enu = func(lat, lon, alat, alon) {
    var mid_rad = 0.5 * (lat + alat) * DEG_TO_RAD;
    var east  = (lon - alon) * DEG_TO_RAD * 6378137.0 * math.cos(mid_rad);
    var north = (lat - alat) * DEG_TO_RAD * 6378137.0;
    return [east, north];
};

var circle_segment_ts = func(ax, ay, bx, by, r) {
    var dx = bx - ax;
    var dy = by - ay;
    var a = dx * dx + dy * dy;
    if (a < 1e-6) return [];

    var b = 2.0 * (ax * dx + ay * dy);
    var c = ax * ax + ay * ay - r * r;
    var disc = b * b - 4.0 * a * c;
    if (disc < 0.0) return [];

    var s = math.sqrt(disc);
    var ts = [];
    var t1 = (-b - s) / (2.0 * a);
    var t2 = (-b + s) / (2.0 * a);
    if (t1 >= 0.0 and t1 <= 1.0) append(ts, t1);
    if (t2 >= 0.0 and t2 <= 1.0 and math.abs(t2 - t1) > 1e-6) append(ts, t2);
    return ts;
};

var RouteLeader = {
    new: func(addon_node) {
        var m = { parents: [RouteLeader] };
        m.addon_node = addon_node;

        m.running = 0;
        m.active = 0;
        m.suppress_active_listener = 0;
        m.syncing_offset = 0;

        m.repositioning = 0;

        m.model_node = nil;

        m.plan_hash = "";
        m.cache_reason = "";
        m.points = [];
        m.leg_dists = [];
        m.leg_alts = [];
        m.corners = [];
        m.seg_bearings = [];
        m.dep_alt_seeded = 0;
        m.arr_alt_seeded = 0;
        m.total_dist_m = 0.0;

        # Episode state (raw intersections only)
        m.in_episode = 0;
        m.anchor_a_m = nil;
        m.anchor_b_m = nil;
        m.last_raw_cum_m = nil;
        m.end_handoff_done = 0;

        m.timer = maketimer(0.1, m, func { me.update(); });
        m.timer.simulatedTime = 1;

        return m;
    },

    prop: func(name, default_val) {
        var v = getprop(BASE_PROP ~ "/" ~ name);
        return (v == nil) ? default_val : v;
    },

    num_prop: func(name, default_val) {
        var v = num(me.prop(name, default_val));
        return (v == nil) ? default_val : v;
    },

    lead_radius_nm: func() {
        var raw_min = me.num_prop("min-lead-radius-nm", 0.01);
        var min_r_nm = math.max(0.01, math.abs(raw_min));
        return math.max(min_r_nm, math.abs(me.num_prop("lead-radius-nm", 0.75)));
    },

    lead_radius_m: func() {
        return me.lead_radius_nm() * M_PER_NM;
    },

    endpoint_zone_m: func() {
        var d_nm = math.abs(me.num_prop("default-distance-nm", 0.40));
        return 2.0 * d_nm * M_PER_NM;
    },

    episode_max_jump_m: func() {
        var cfg_nm = me.num_prop("episode-max-jump-nm", 0.0);
        if (cfg_nm != nil and cfg_nm > 0.0) {
            return cfg_nm * M_PER_NM;
        }
        return me.lead_radius_m();
    },

    offset_factor: func() {
        return math.max(0.1, math.abs(me.num_prop("offset-factor", 1.0)));
    },

    default_offset_frac: func() {
        var r_nm = me.lead_radius_nm();
        var denom = me.offset_factor() * r_nm;
        if (denom <= 1e-6) return 0.0;

        var raw_dist = getprop(BASE_PROP ~ "/default-distance-nm");
        if (raw_dist == nil) return 0.0;

        var d_nm = num(raw_dist);
        if (d_nm == nil) return 0.0;

        return clamp((d_nm - r_nm) / denom, -1.0, 1.0);
    },

    sync_offset_from_frac: func(refresh=1, force=0) {
        if (me.syncing_offset and !force) return;
        me.syncing_offset = 1;

        var r_nm = me.lead_radius_nm();
        var factor = me.offset_factor();
        var raw_frac = num(getprop(BASE_PROP ~ "/offset-frac"));
        var frac = clamp((raw_frac == nil) ? 0.0 : raw_frac, -1.0, 1.0);
        setprop(BASE_PROP ~ "/offset-nm", frac * factor * r_nm);

        me.syncing_offset = 0;
        if (refresh) me.refresh_if_active();
    },

    apply_default_distance: func(refresh=0) {
        me.syncing_offset = 1;
        setprop(BASE_PROP ~ "/offset-frac", me.default_offset_frac());
        me.syncing_offset = 0;
        me.sync_offset_from_frac(refresh, 1);
    },

    reset_episode: func() {
        me.in_episode = 0;
        me.anchor_a_m = nil;
        me.anchor_b_m = nil;
        me.last_raw_cum_m = nil;
        me.end_handoff_done = 0;
    },

    set_status: func(msg) {
        if (getprop(BASE_PROP ~ "/status") == msg) return;
        setprop(BASE_PROP ~ "/status", msg);
        print("Route Leader: " ~ msg);
    },

    set_active_prop: func(val) {
        me.suppress_active_listener = 1;
        setprop(BASE_PROP ~ "/active", val ? 1 : 0);
        setprop(BASE_PROP ~ "/active-label", val ? "ACTIVE" : "OFF");
        me.suppress_active_listener = 0;
    },

    compute_plan_hash: func(fp) {
        if (fp == nil) return "";
        var sz = fp.getPlanSize();
        var h = sprintf("%d:", sz);
        for (var i = 0; i < sz; i += 1) {
            var leg = fp.getWP(i);
            if (leg == nil) continue;
            var alt = get_leg_alt_ft(leg);
            var wp_id = safe_id(leg) or "";
            var wp_lat = num(safe_lat(leg)) or 0.0;
            var wp_lon = num(safe_lon(leg)) or 0.0;
            h ~= sprintf("%s(%.4f,%.4f,%s)|",
                wp_id, wp_lat, wp_lon, (alt == nil) ? "n" : sprintf("%.0f", alt));
        }
        return h;
    },

    build_corners: func(fp) {
        me.corners = [];
        if (fp == nil) return;
        var sz = fp.getPlanSize();
        if (sz < 3) return;

        var wp_coords = [];
        for (var i = 0; i < sz; i += 1) {
            var leg = fp.getWP(i);
            var lat = safe_lat(leg);
            var lon = safe_lon(leg);
            if (lat == nil or lon == nil) {
                append(wp_coords, nil);
            } else {
                append(wp_coords, geo.Coord.new().set_latlon(lat, lon));
            }
        }

        for (var i = 1; i < sz - 1; i += 1) {
            var prev_c = wp_coords[i - 1];
            var cur_c  = wp_coords[i];
            var next_c = wp_coords[i + 1];
            if (prev_c == nil or cur_c == nil or next_c == nil) continue;
            if (prev_c.distance_to(cur_c) < 1.0 or cur_c.distance_to(next_c) < 1.0) continue;

            var b_in  = prev_c.course_to(cur_c);
            var b_out = cur_c.course_to(next_c);
            var delta = course_delta(b_in, b_out);
            append(me.corners, {
                dist_m: me.leg_dists[i],
                delta_deg: delta
            });
        }
    },

    compute_seg_bearings: func() {
        me.seg_bearings = [];
        var n = size(me.points);
        if (n < 2) return;

        for (var i = 0; i < n - 1; i += 1) {
            var a = me.points[i];
            var b = me.points[i + 1];
            var ca = geo.Coord.new().set_latlon(a.lat, a.lon);
            var cb = geo.Coord.new().set_latlon(b.lat, b.lon);
            var brg = (ca.distance_to(cb) > 1e-3) ? ca.course_to(cb) : 0.0;
            append(me.seg_bearings, brg);
        }
    },

    seed_endpoint_alts: func(force_start=0, force_end=0) {
        var n_alts = size(me.leg_alts);
        var n_pts = size(me.points);
        if (n_alts == 0 or n_pts == 0) return;

        if (force_start or !me.dep_alt_seeded) {
            var g_start = ground_elev_ft(me.points[0].lat, me.points[0].lon);
            if (g_start != nil) {
                me.leg_alts[0] = g_start;
                me.dep_alt_seeded = 1;
            }
        }

        var last_idx = n_alts - 1;
        if (force_end or !me.arr_alt_seeded) {
            var end_pt = me.points[n_pts - 1];
            var g_end = ground_elev_ft(end_pt.lat, end_pt.lon);
            if (g_end != nil) {
                me.leg_alts[last_idx] = g_end;
                me.arr_alt_seeded = 1;
            }
        }
    },

    ensure_cache: func() {
        var fp = flightplan();
        var sz = (fp == nil) ? 0 : fp.getPlanSize();
        if (fp == nil or sz < 3) {
            me.points = [];
            me.leg_dists = [];
            me.leg_alts = [];
            me.corners = [];
            me.seg_bearings = [];
            me.dep_alt_seeded = 0;
            me.arr_alt_seeded = 0;
            me.total_dist_m = 0.0;
            me.plan_hash = "";
            me.reset_episode();
            me.cache_reason = (sz > 0)
                ? "Need at least 3 WPs for corridor profile"
                : "Searching: waiting for flight plan";
            return 0;
        }

        var h = me.compute_plan_hash(fp);
        if (h == me.plan_hash and size(me.points) >= 2) {
            me.cache_reason = "";
            return 1;
        }

        me.plan_hash = h;
        me.cache_reason = "";
        me.points = [];
        me.leg_dists = [];
        me.leg_alts = [];
        me.corners = [];
        me.seg_bearings = [];
        me.dep_alt_seeded = 0;
        me.arr_alt_seeded = 0;
        me.total_dist_m = 0.0;
        me.reset_episode();

        var dedup_ft = math.max(0.0, me.num_prop("polyline-dedup-ft", 1.6));
        var dedup_m = dedup_ft / FT_PER_M;
        var cum = 0.0;
        var prev_coord = nil;

        for (var i = 0; i < sz; i += 1) {
            var leg = fp.getWP(i);
            append(me.leg_alts, get_leg_alt_ft(leg));

            var path_pts = safe_leg_path(leg);
            if (path_pts != nil and size(path_pts) > 0) {
                foreach (var pt; path_pts) {
                    if (pt == nil or pt.lat == nil or pt.lon == nil) continue;
                    var c = geo.Coord.new().set_latlon(pt.lat, pt.lon);
                    if (prev_coord != nil) {
                        var step = prev_coord.distance_to(c);
                        if (step < dedup_m) continue;
                        cum += step;
                    }
                    append(me.points, { lat: pt.lat, lon: pt.lon, cumdist_m: cum, leg_idx: i });
                    prev_coord = c;
                }
            } elsif (leg != nil) {
                var lat = safe_lat(leg);
                var lon = safe_lon(leg);
                if (lat != nil and lon != nil) {
                    var c = geo.Coord.new().set_latlon(lat, lon);
                    if (prev_coord != nil) {
                        var step = prev_coord.distance_to(c);
                        if (step >= dedup_m) {
                            cum += step;
                            append(me.points, { lat: lat, lon: lon, cumdist_m: cum, leg_idx: i });
                            prev_coord = c;
                        }
                    } else {
                        append(me.points, { lat: lat, lon: lon, cumdist_m: cum, leg_idx: i });
                        prev_coord = c;
                    }
                }
            }
            append(me.leg_dists, cum);
        }

        me.total_dist_m = cum;
        me.seed_endpoint_alts(1, 1);
        me.build_corners(fp);
        me.compute_seg_bearings();
        return (size(me.points) >= 2);
    },

    resolve_model_path: func() {
        var default_prop = me.prop("default-model-prop", "/sim/multiplay/default-model");
        var mp_default = non_empty_str(getprop(default_prop));
        var fallback = non_empty_str(me.prop("fallback-model-path", "Models/Geometry/glider.ac")) or "Models/Geometry/glider.ac";
        return (mp_default != nil) ? mp_default : fallback;
    },

    create_model_node: func() {
        if (me.model_node != nil) return;

        var models_root = props.globals.getNode("/models", 1);
        var node = models_root.addChild("model");
        node.getNode("name", 1).setValue(me.prop("model-node-name", "route-leader"));
        node.getNode("path", 1).setValue(me.resolve_model_path());
        node.getNode("latitude-deg-prop", 1).setValue(BASE_PROP ~ "/latitude-deg");
        node.getNode("longitude-deg-prop", 1).setValue(BASE_PROP ~ "/longitude-deg");
        node.getNode("elevation-ft-prop", 1).setValue(BASE_PROP ~ "/elevation-ft");
        node.getNode("heading-deg-prop", 1).setValue(BASE_PROP ~ "/heading-deg");
        node.getNode("pitch-deg-prop", 1).setValue(BASE_PROP ~ "/pitch-deg");
        node.getNode("roll-deg-prop", 1).setValue(BASE_PROP ~ "/roll-deg");
        node.getNode("enable-hot", 1).setBoolValue(0);
        node.getNode("load", 1).setBoolValue(1);

        me.model_node = node;
    },

    destroy_model_node: func() {
        if (me.model_node != nil) {
            me.model_node.remove();
            me.model_node = nil;
        }
    },

    clear_leader_model: func(reason, keep_active=1, reset_offset=0) {
        me.reset_episode();
        me.destroy_model_node();
        if (reset_offset) {
            me.apply_default_distance(0);
        }
        if (!keep_active) {
            me.active = 0;
            me.set_active_prop(0);
        }
        if (reason != nil and reason != "") {
            me.set_status(reason);
        }
    },

    deactivate: func(reason, keep_intent=0) {
        me.active = 0;
        me.reset_episode();
        me.destroy_model_node();
        setprop(BASE_PROP ~ "/active-label", "OFF");
        if (!keep_intent) {
            me.set_active_prop(0);
        }
        if (reason != nil and reason != "") {
            me.set_status(reason);
        }
    },

    on_reinit_signal: func(is_starting) {
        if (is_starting) {
            me.repositioning = 1;
            if (me.active) {
                me.deactivate("Repositioning - leader turned off");
            } else {
                me.reset_episode();
                me.destroy_model_node();
            }
            return;
        }

        me.repositioning = 0;
    },

    on_plan_event: func(reason) {
        me.plan_hash = "";
        if (me.active) {
            me.deactivate(reason);
        } else {
            me.reset_episode();
            me.destroy_model_node();
        }
    },

    find_candidate_cums_m: func() {
        var ulat = num(getprop("/position/latitude-deg")) or 0.0;
        var ulon = num(getprop("/position/longitude-deg")) or 0.0;
        var r_m = me.lead_radius_m();

        var n = size(me.points);
        var raw = [];

        for (var i = 0; i < n - 1; i += 1) {
            var a = me.points[i];
            var b = me.points[i + 1];

            var a_enu = to_enu(a.lat, a.lon, ulat, ulon);
            var b_enu = to_enu(b.lat, b.lon, ulat, ulon);

            var ts = circle_segment_ts(a_enu[0], a_enu[1], b_enu[0], b_enu[1], r_m);
            foreach (var t; ts) {
                append(raw, a.cumdist_m + t * (b.cumdist_m - a.cumdist_m));
            }
        }

        if (size(raw) == 0) return [];

        raw = sort(raw, func(x, y) { return x - y; });
        var dedup = [raw[0]];
        for (var i = 1; i < size(raw); i += 1) {
            if (math.abs(raw[i] - dedup[size(dedup) - 1]) > 0.5) {
                append(dedup, raw[i]);
            }
        }
        return dedup;
    },

    vec_alignment: func(p0, p1, q0, q1) {
        if (p0 == nil or p1 == nil or q0 == nil or q1 == nil) return -2.0;
        var v1 = to_enu(p1.lat, p1.lon, p0.lat, p0.lon);
        var v2 = to_enu(q1.lat, q1.lon, q0.lat, q0.lon);
        var n1 = math.sqrt(v1[0] * v1[0] + v1[1] * v1[1]);
        var n2 = math.sqrt(v2[0] * v2[0] + v2[1] * v2[1]);
        if (n1 < 1e-3 or n2 < 1e-3) return -2.0;
        return (v1[0] * v2[0] + v1[1] * v2[1]) / (n1 * n2);
    },

    select_episode_raw_cum_m: func(candidates) {
        if (candidates == nil or size(candidates) == 0) return nil;

        var slow_kt = math.max(0.0, math.abs(me.num_prop("slow-speed-kt", 5.0)));
        var gs_kt = num(getprop("/velocities/groundspeed-kt"));
        if (gs_kt == nil) gs_kt = 0.0;
        var slow = (math.abs(gs_kt) < slow_kt);

        var max_jump_m = me.episode_max_jump_m();
        var min_sep_m = math.max(1.0, math.abs(me.num_prop("anchor-min-sep-m", 5.0)));

        # Fresh episode start (offset resets to default)
        if (!me.in_episode) {
            me.in_episode = 1;
            me.apply_default_distance(0);
            var start_c = candidates[size(candidates) - 1];
            if (slow and me.total_dist_m > 1e-3) {
                var half_dist_m = 0.5 * me.total_dist_m;
                if (candidates[0] < half_dist_m) {
                    start_c = candidates[0];
                }
            }
            me.anchor_a_m = nil;
            me.anchor_b_m = start_c;
            me.last_raw_cum_m = start_c;
            me.end_handoff_done = 0;
            return start_c;
        }

        # If forward crossing just exited F, hand off to trailing intersection c_back
        # and shift offset by (old_raw - c_back) so leader position stays continuous
        # even when cross-track error makes F - c_back < 2 * R.
        var r_m = me.lead_radius_m();
        var end_tol_m = math.max(50.0, 0.15 * r_m);
        if (!me.end_handoff_done and me.anchor_b_m != nil and (me.total_dist_m - me.anchor_b_m) <= end_tol_m) {
            var has_near_end = 0;
            foreach (var c; candidates) {
                if (c >= me.anchor_b_m - end_tol_m) {
                    has_near_end = 1;
                    break;
                }
            }
            if (!has_near_end) {
                var c_back = candidates[size(candidates) - 1];
                var old_raw = (me.last_raw_cum_m != nil) ? me.last_raw_cum_m : me.anchor_b_m;
                var gap_m = old_raw - c_back;
                if (gap_m > 0.0 and gap_m <= 2.5 * r_m) {
                    me.end_handoff_done = 1;

                    var r_nm = me.lead_radius_nm();
                    var factor = me.offset_factor();
                    var cur_frac = clamp(me.num_prop("offset-frac", 0.0), -1.0, 1.0);
                    var old_offset_nm = cur_frac * factor * r_nm;
                    var new_offset_nm = (gap_m / M_PER_NM) + old_offset_nm;
                    var new_frac = clamp(new_offset_nm / (factor * r_nm), -1.0, 1.0);

                    me.syncing_offset = 1;
                    setprop(BASE_PROP ~ "/offset-frac", new_frac);
                    setprop(BASE_PROP ~ "/offset-nm", new_frac * factor * r_nm);
                    me.syncing_offset = 0;

                    me.anchor_a_m = nil;
                    me.anchor_b_m = c_back;
                    me.last_raw_cum_m = c_back;
                    return c_back;
                }
            }
        }

        # Keep only non-jump candidates relative to B; if none qualify, hold AB and B
        var near_b = [];
        if (me.anchor_b_m != nil) {
            foreach (var c; candidates) {
                if (math.abs(c - me.anchor_b_m) <= max_jump_m) {
                    append(near_b, c);
                }
            }
        } else {
            near_b = candidates;
        }

        if (size(near_b) == 0) {
            return (me.last_raw_cum_m != nil) ? me.last_raw_cum_m : me.anchor_b_m;
        }

        var chosen = near_b[size(near_b) - 1];

        if (slow and me.total_dist_m > 1e-3) {
            var half_dist_m = 0.5 * me.total_dist_m;
            var cover_ref_m = (me.anchor_b_m != nil) ? me.anchor_b_m : near_b[0];
            var low_mode = (cover_ref_m < half_dist_m) ? 1 : 0;
            chosen = low_mode ? near_b[0] : near_b[size(near_b) - 1];
        } elsif (me.anchor_a_m == nil and me.anchor_b_m != nil) {
            var best_fwd = nil;
            var best_any = near_b[0];
            var best_any_d = math.abs(best_any - me.anchor_b_m);
            foreach (var c; near_b) {
                if (c >= me.anchor_b_m and (best_fwd == nil or c < best_fwd)) {
                    best_fwd = c;
                }
                var d = math.abs(c - me.anchor_b_m);
                if (d < best_any_d) {
                    best_any_d = d;
                    best_any = c;
                }
            }
            chosen = (best_fwd != nil) ? best_fwd : best_any;
        } elsif (me.anchor_a_m != nil and me.anchor_b_m != nil) {
            if (size(near_b) == 1) {
                chosen = near_b[0];
            } else {
                var pt_a = me.sample_path(me.anchor_a_m);
                var pt_b = me.sample_path(me.anchor_b_m);
                var has_at_b = 0;
                var best_score = -2.0;
                var best_c = nil;

                foreach (var c; near_b) {
                    if (math.abs(c - me.anchor_b_m) < 1e-3) {
                        has_at_b = 1;
                        continue;
                    }
                    var score = me.vec_alignment(pt_a, pt_b, pt_b, me.sample_path(c));
                    if (best_c == nil or score > best_score + 1e-4 or (math.abs(score - best_score) <= 1e-4 and c > best_c)) {
                        best_score = score;
                        best_c = c;
                    }
                }

                if (best_c != nil and best_score > -1.5 and (!has_at_b or best_score > 0.0)) {
                    chosen = best_c;
                } else {
                    return (me.last_raw_cum_m != nil) ? me.last_raw_cum_m : me.anchor_b_m;
                }
            }
        }

        if (me.anchor_b_m == nil) {
            me.anchor_b_m = chosen;
        } elsif (math.abs(chosen - me.anchor_b_m) >= min_sep_m) {
            me.anchor_a_m = me.anchor_b_m;
            me.anchor_b_m = chosen;
        }

        me.last_raw_cum_m = chosen;
        return chosen;
    },

    activate_or_place: func() {
        var ok = 0;
        var err = [];
        call(func {
            me.active = 1;
            me.reset_episode();
            me.set_active_prop(1);

            if (!me.ensure_cache()) {
                var reason = (me.cache_reason != "") ? me.cache_reason : "Searching: waiting for flight plan";
                me.clear_leader_model(reason, 1, 1);
                return;
            }

            var candidates = me.find_candidate_cums_m();
            if (size(candidates) == 0) {
                me.clear_leader_model("Searching: no route crossing", 1, 1);
                return;
            }

            me.create_model_node();
            me.update();
            ok = 1;
        }, nil, err);

        if (size(err)) {
            print("RL activate error: ", err[0]);
            me.clear_leader_model("Activation error (searching)", 1, 1);
            return 0;
        }
        return ok;
    },

    refresh_if_active: func() {
        if (me.active and !me.repositioning) {
            me.update_position();
        }
    },

    sample_path: func(dist_m) {
        var n = size(me.points);
        if (n < 2) return nil;

        var d = clamp(dist_m, 0.0, me.total_dist_m);

        var lo = 0;
        var hi = n - 2;
        while (lo < hi) {
            var mid = int((lo + hi) / 2);
            if (me.points[mid + 1].cumdist_m < d) lo = mid + 1;
            else hi = mid;
        }

        var a = me.points[lo];
        var b = me.points[lo + 1];
        var span = b.cumdist_m - a.cumdist_m;
        var t = (span > 1e-3) ? (d - a.cumdist_m) / span : 0.0;

        var lat = a.lat + t * (b.lat - a.lat);
        var lon = a.lon + t * (b.lon - a.lon);

        var bearing = (lo < size(me.seg_bearings)) ? me.seg_bearings[lo] : 0.0;

        return { lat: lat, lon: lon, bearing_deg: bearing, dist_m: d };
    },

    departure_alt_ft: func(fallback_ft) {
        if (size(me.leg_alts) > 0 and me.leg_alts[0] != nil) {
            return me.leg_alts[0];
        }
        var apt_elev = num(getprop("/sim/presets/altitude-ft"));
        if (apt_elev != nil and apt_elev > 0) return apt_elev;
        var gnd_ft = num(getprop("/position/ground-elev-ft"));
        if (gnd_ft != nil) return gnd_ft;
        return fallback_ft;
    },

    angle_alt_ft: func(d0, a0, d1, a1, dist_m, deg) {
        var span_m = d1 - d0;
        if (span_m <= 1e-3 or dist_m <= d0) return a0;
        if (dist_m >= d1) return a1;

        var delta_ft = a1 - a0;
        if (math.abs(delta_ft) < 1.0) return a0;

        var deg_clamped = clamp(math.abs(deg), 0.1, 45.0);
        var slope_ft_per_m = FT_PER_M * math.tan(deg_clamped * DEG_TO_RAD);
        var req_m = math.abs(delta_ft) / math.max(1e-6, slope_ft_per_m);

        if (req_m >= span_m) {
            return a0 + ((dist_m - d0) / span_m) * delta_ft;
        }

        if (delta_ft < 0.0) {
            var tod_m = d1 - req_m;
            if (dist_m <= tod_m) return a0;
            return a0 - (dist_m - tod_m) * slope_ft_per_m;
        } else {
            var toc_m = d0 + req_m;
            if (dist_m >= toc_m) return a1;
            return a0 + (dist_m - d0) * slope_ft_per_m;
        }
    },

    interpolate_altitude: func(dist_m, fallback_ft) {
        var n = size(me.leg_dists);
        if (n == 0) return fallback_ft;

        var start_ft = me.departure_alt_ft(fallback_ft);
        if (dist_m < 0.0) return start_ft;

        var prev_idx = -1;
        var next_idx = -1;
        for (var i = 0; i < n; i += 1) {
            if (me.leg_alts[i] == nil) continue;
            if (me.leg_dists[i] <= dist_m) prev_idx = i;
            elsif (next_idx < 0) {
                next_idx = i;
                break;
            }
        }

        if (prev_idx >= 0 and next_idx >= 0) {
            var d0 = me.leg_dists[prev_idx];
            var d1 = me.leg_dists[next_idx];
            var a0 = me.leg_alts[prev_idx];
            var a1 = me.leg_alts[next_idx];
            var deg = (a1 >= a0)
                ? me.num_prop("climb-angle-deg", 4.5)
                : me.num_prop("descent-angle-deg", 3.0);
            return me.angle_alt_ft(d0, a0, d1, a1, dist_m, deg);
        }
        if (prev_idx >= 0) return me.leg_alts[prev_idx];
        if (next_idx >= 0) {
            var d1 = me.leg_dists[next_idx];
            var a1 = me.leg_alts[next_idx];
            if (d1 > 1e-3 and dist_m < d1) {
                var deg = (a1 >= start_ft)
                    ? me.num_prop("climb-angle-deg", 4.5)
                    : me.num_prop("descent-angle-deg", 3.0);
                return me.angle_alt_ft(0.0, start_ft, d1, a1, dist_m, deg);
            }
            return a1;
        }
        return fallback_ft;
    },

    compute_corner_roll_deg: func(dist_m) {
        if (size(me.corners) == 0) return 0.0;

        var window_m = 0.25 * M_PER_NM;
        var max_bank = math.max(0.0, me.num_prop("max-bank-deg", 30.0));
        var full_angle_deg = math.max(1.0, me.num_prop("corner-full-angle-deg", 60.0));

        var best_roll = 0.0;
        foreach (var c; me.corners) {
            var d_err = math.abs(dist_m - c.dist_m);
            if (d_err >= window_m) continue;

            var abs_delta = math.abs(c.delta_deg);
            if (abs_delta < 0.5) continue;

            var weight = 1.0 - (d_err / window_m);
            var scale = clamp(abs_delta / full_angle_deg, 0.0, 1.0);
            var sign = (c.delta_deg >= 0.0) ? 1.0 : -1.0;
            var roll = sign * max_bank * scale * weight;

            if (math.abs(roll) > math.abs(best_roll)) {
                best_roll = roll;
            }
        }
        return best_roll;
    },

    update_position: func() {
        if (!me.active or me.repositioning or !me.ensure_cache()) return nil;

        var candidates = me.find_candidate_cums_m();
        if (size(candidates) == 0) {
            me.clear_leader_model("Searching: no route crossing", 1, 1);
            return nil;
        }

        var raw_cum_m = me.select_episode_raw_cum_m(candidates);
        if (raw_cum_m == nil) return nil;

        var r_m = me.lead_radius_m();
        var factor = me.offset_factor();
        var frac = clamp(me.num_prop("offset-frac", 0.0), -1.0, 1.0);

        var raw_dist_m = raw_cum_m + frac * factor * r_m;
        var target_dist_m = clamp(raw_dist_m, 0.0, me.total_dist_m);

        var sample = me.sample_path(target_dist_m);
        if (sample == nil) return nil;

        var ulat = num(getprop("/position/latitude-deg")) or 0.0;
        var ulon = num(getprop("/position/longitude-deg")) or 0.0;
        var plane_coord = geo.Coord.new().set_latlon(ulat, ulon);
        var leader_coord = geo.Coord.new().set_latlon(sample.lat, sample.lon);

        var heading_deg = num(getprop("/orientation/heading-deg")) or 0.0;
        var crs = plane_coord.course_to(leader_coord);
        var clock = 12;
        if (crs != nil and plane_coord.distance_to(leader_coord) > 1.0) {
            var rel_brg = course_delta(heading_deg, crs);
            if (rel_brg < 0.0) rel_brg += 360.0;
            clock = int((rel_brg + 15.0) / 30.0);
            if (clock == 0 or clock > 12) clock = 12;
        }

        var covered_pct = 0.0;
        if (me.total_dist_m > 1e-3) {
            covered_pct = clamp((target_dist_m / me.total_dist_m) * 100.0, 0.0, 100.0);
        }

        var shown_nm = target_dist_m / M_PER_NM;
        setprop(BASE_PROP ~ "/along-track-m", target_dist_m);
        setprop(BASE_PROP ~ "/along-track-nm", shown_nm);

        var ualt = num(getprop("/position/altitude-ft")) or 0.0;
        var alt_ft = me.interpolate_altitude(sample.dist_m, ualt);

        var zone_m = me.endpoint_zone_m();
        var d_end_start = math.max(0.0, me.total_dist_m - zone_m);
        if (zone_m > 1e-3 and (sample.dist_m <= zone_m or sample.dist_m >= d_end_start)) {
            var g_ft = ground_elev_ft(sample.lat, sample.lon);
            if (g_ft != nil and alt_ft < g_ft + 0.1) {
                alt_ft = g_ft + 0.1;
            }
        }

        var band_ft = math.max(1.0, math.abs(me.num_prop("alt-band-ft", 250.0)));
        var delta_ft = alt_ft - ualt;
        var abs_delta = math.abs(delta_ft);

        var new_status = nil;
        if (abs_delta <= band_ft) {
            new_status = sprintf("Leader at %d o'clock, route %.0f%%.", clock, covered_pct);
        } else {
            var dir = (delta_ft > 0.0) ? "above" : "below";
            if (abs_delta <= 2.0 * band_ft) {
                new_status = sprintf("Leader at %d o'clock %s, route %.0f%%.", clock, dir, covered_pct);
            } else {
                new_status = sprintf("Leader at %d o'clock, a lot %s, route %.0f%%.", clock, dir, covered_pct);
            }
        }

        if (getprop(BASE_PROP ~ "/status") != new_status) {
            setprop(BASE_PROP ~ "/status", new_status);
        }

        var look_ft = math.max(33.0, me.num_prop("pitch-window-ft", 656.0));
        var look_m = look_ft / FT_PER_M;
        var a_back = me.interpolate_altitude(sample.dist_m - look_m, alt_ft);
        var a_fwd  = me.interpolate_altitude(sample.dist_m + look_m, alt_ft);
        var max_pitch = me.num_prop("max-pitch-deg", 5.0);
        var pitch_deg = clamp(
            math.atan2(a_fwd - a_back, 2.0 * look_ft) * RAD_TO_DEG,
            -max_pitch, max_pitch
        );

        var roll_deg = me.compute_corner_roll_deg(sample.dist_m);

        # Ensure the model node exists before writing properties so re-acquisition works.
        me.create_model_node();

        setprop(BASE_PROP ~ "/latitude-deg", sample.lat);
        setprop(BASE_PROP ~ "/longitude-deg", sample.lon);
        setprop(BASE_PROP ~ "/elevation-ft", alt_ft);
        setprop(BASE_PROP ~ "/heading-deg", sample.bearing_deg);
        setprop(BASE_PROP ~ "/pitch-deg", pitch_deg);
        setprop(BASE_PROP ~ "/roll-deg", roll_deg);

        return sample;
    },

    update: func() {
        if (!me.active) {
            setprop(BASE_PROP ~ "/dbg", "inactive");
            return;
        }
        if (me.repositioning) {
            setprop(BASE_PROP ~ "/dbg", "reinit");
            return;
        }
        if (!me.ensure_cache()) {
            var reason = (me.cache_reason != "") ? me.cache_reason : "Searching: waiting for flight plan";
            me.clear_leader_model(reason, 1, 1);
            setprop(BASE_PROP ~ "/dbg", "cache-fail pts=" ~ size(me.points));
            return;
        }
        if (!me.dep_alt_seeded or !me.arr_alt_seeded) {
            me.seed_endpoint_alts(0, 0);
        }
        setprop(BASE_PROP ~ "/dbg", "ok");

        var err = [];
        call(func { me.update_position(); }, nil, err);
        if (size(err)) {
            setprop(BASE_PROP ~ "/dbg", "err");
            print("RL update error: ", err[0]);
        }
    },

    apply_timer_rate: func() {
        if (me.timer == nil) return;
        var hz_min = math.max(0.1, me.num_prop("min-update-hz", 1.0));
        var hz_max = math.max(hz_min, me.num_prop("max-update-hz", 30.0));
        var hz = clamp(me.num_prop("update-hz", 10.0), hz_min, hz_max);
        me.timer.restart(1.0 / hz);
    },

    start: func() {
        if (me.running) {
            me.clear_leader_model("FDM reset - searching", 1, 1);
            me.apply_timer_rate();
            return;
        }
        me.running = 1;
        me.reset_episode();
        me.apply_default_distance(0);
        me.apply_timer_rate();
        me.timer.start();
    },

    stop: func() {
        me.running = 0;
        me.repositioning = 0;
        if (me.timer != nil) me.timer.stop();
        me.deactivate("Stopped");
    }
};

var leader = nil;

var main = func(addon) {
    leader = RouteLeader.new(addon.node);

    setlistener(BASE_PROP ~ "/active", func(n) {
        if (leader == nil or leader.suppress_active_listener) return;
        if (n.getBoolValue()) {
            leader.activate_or_place();
        } else {
            leader.deactivate("Leader off");
        }
    }, 0, 0);

    setlistener(BASE_PROP ~ "/offset-frac", func {
        if (leader != nil) leader.sync_offset_from_frac(1);
    }, 0, 0);

    setlistener(BASE_PROP ~ "/lead-radius-nm", func {
        if (leader != nil) {
            leader.reset_episode();
            leader.apply_default_distance(1);
        }
    }, 0, 0);

    setlistener(BASE_PROP ~ "/update-hz", func {
        if (leader != nil) leader.apply_timer_rate();
    }, 0, 0);

    foreach (var entry; [
        { sig: "/autopilot/route-manager/signals/edited", reason: "Flight plan edited - leader turned off" },
        { sig: "/autopilot/route-manager/signals/flightplan-changed", reason: "Flight plan changed - leader turned off" }
    ]) {
        setlistener(entry.sig, func {
            if (leader != nil) leader.on_plan_event(entry.reason);
        }, 0, 1);
    }

    setlistener("/sim/signals/reinit", func(n) {
        if (leader != nil) leader.on_reinit_signal(n.getBoolValue());
    }, 0, 0);

    setlistener("/sim/signals/fdm-initialized", func {
        if (leader != nil) {
            leader.start();
        }
    }, 1, 0);

    setlistener("/sim/signals/exit", func {
        if (leader != nil) leader.stop();
    }, 0, 0);

    setlistener(BASE_PROP ~ "/offset-factor", func {
        if (leader != nil) leader.apply_default_distance(1);
    }, 0, 0);
};
