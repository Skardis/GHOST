// GHOST (ESP32-S3-Zero + DLTech USB-C Male-Male Coupler) Rugged Enclosure
// Render mode: "all" | "bottom" | "top" | "cap" | "assembled"
part = "all";

// Waveshare ESP32-S3-Zero dimensions (mm)
esp_w = 17.97;
esp_l = 23.82;
esp_pcb_h = 1.45;
esp_total_h = 4.75;
esp_usb_center_h = 3.10;

// DLTech USB-C male-to-male adapter (DLTech010) dimensions (mm)
adapter_w = 10.75;
adapter_l = 19.00;
adapter_h = 6.20;
total_internal_l = 46.03;

// Exposed USB-C male plug dimensions (mm)
usb_plug_w = 8.4;
usb_plug_h = 2.6;
usb_plug_l = 6.72;

// Top lid feature positions (relative to ESP32 rear edge and center X)
enable_led_hole = true;
led_x = 0.87;
led_y_from_rear = 15.45;

enable_boot_holes = true;
boot_x = -4.09;
boot_y_from_rear = 15.45;
reset_x = 4.82;
reset_y_from_rear = 15.45;

enable_logo = true;
use_heatset_inserts = false; // false = M2 self-tapping (1.75mm), true = M2x3 heat-set (3.2mm)

// Enclosure & mechanical tolerances (mm)
tol = 0.4;
cap_tol = 0.22; // Per-side plastic-on-plastic clearance on stepped neck
wall = 3.0;
bottom_wall = 2.2;
top_wall = 2.4;
front_wall = 0.0; // Flush with adapter front face so 100% of 6.8mm USB-C plug engages recessed ports
adapter_z_clearance = 0.50; // Headroom above adapter for crush ribs or top-only 0.5-0.8mm foam tape
enable_crush_ribs = true;   // true = 2x 0.40mm printed crush ribs; false = flat 0.50mm top pocket for double-sided foam/silicone tape (or thin B-7000 film on smooth aluminum adapters to prevent axial pull-out while preserving exact coaxial floor height)
rear_zone = 8.4;
corner_r = 2.6;
lip_w = 1.2;    // 3 clean perimeters at 0.4mm nozzle
lip_h = 1.0;
lip_tol = 0.24; // PETG-safe perimeter clearance
neck_l = 4.0;   // Stepped front collar length for body-mounted protective cap
neck_corner_r = 2.0;

$fn = 48;

// Derived layout geometry
esp_cut_w = esp_w + tol;
adapter_cut_w = adapter_w + tol;
outer_w = max(esp_cut_w + 2 * wall, adapter_cut_w + 14.0);
neck_w = adapter_cut_w + 8.6; // 4.3mm wall beside adapter; strictly < outer_w - 2 * corner_r

esp_y0 = rear_zone;
esp_y1 = esp_y0 + esp_l + tol;
adapter_y1 = esp_y0 + total_internal_l + tol;
outer_l = adapter_y1 + front_wall;
neck_y0 = outer_l - neck_l;

// Coaxial USB-C alignment (no static vertical bend on mated connector)
usb_center_rel = max(esp_usb_center_h, adapter_h / 2);
esp_floor_z = bottom_wall + (usb_center_rel - esp_usb_center_h);
adapter_floor_z = bottom_wall + (usb_center_rel - adapter_h / 2);

esp_top_z = esp_floor_z + esp_total_h + tol;
adapter_top_z = adapter_floor_z + adapter_h + adapter_z_clearance;
cavity_top_z = max(esp_top_z, adapter_top_z);
total_h = cavity_top_z + top_wall;
usb_center_z = bottom_wall + usb_center_rel;

// Centered M2 screw bosses (safe wall >= 1.18mm to both cavity and rebate even with 3.2mm heat-set inserts)
screw_x = (adapter_cut_w / 2 + (outer_w / 2 - lip_w - lip_tol)) / 2;
rear_screw_y = rear_zone / 2;
front_screw_y = (esp_y1 + neck_y0) / 2;
screw_positions = [
    [-screw_x, rear_screw_y],
    [ screw_x, rear_screw_y],
    [-screw_x, front_screw_y],
    [ screw_x, front_screw_y]
];

// Body-mounted protective USB-C cap dimensions (reversible, zero contact with metal plug)
cap_inner_w = neck_w + 2 * cap_tol;
cap_inner_h = total_h + 2 * cap_tol;
cap_wall = 1.8;
cap_tip = 4.6;
cap_plug_clearance = 1.2;
cap_outer_w = cap_inner_w + 2 * cap_wall;
cap_outer_h = cap_inner_h + 2 * cap_wall;
cap_l = cap_tip + usb_plug_l + cap_plug_clearance + neck_l;

// 2D & 3D geometry helpers
module rounded_rect_2d(w, l, r) {
    offset(r = r)
        square([w - 2 * r, l - 2 * r], center = true);
}

module stadium_2d(w, h) {
    r = h / 2;
    hull() {
        translate([-(w - h) / 2, 0]) circle(r = r);
        translate([ (w - h) / 2, 0]) circle(r = r);
    }
}

module ghost_silhouette_2d(scale_f = 1.0) {
    scale([scale_f, scale_f])
    difference() {
        union() {
            // Dome head + lower cloak
            translate([0, 1.4]) circle(r = 3.0);
            polygon([
                [-3.0,  1.4],
                [ 3.0,  1.4],
                [ 3.0, -3.2],
                [ 1.8, -2.1],
                [ 0.0, -3.4],
                [-1.8, -2.1],
                [-3.0, -3.2]
            ]);
        }
        // Minimalist eyes + keyhole mouth
        translate([-1.1, 1.6]) circle(r = 0.65);
        translate([ 1.1, 1.6]) circle(r = 0.65);
        translate([ 0.0, -0.2]) circle(r = 0.55);
    }
}

module chamfered_box(w, l, h, r, ch_bottom = 0.8, ch_top = 0.8) {
    hull() {
        if (ch_bottom > 0) {
            linear_extrude(height = 0.01)
                rounded_rect_2d(w - 2 * ch_bottom, l - 2 * ch_bottom, max(0.5, r - ch_bottom));
            translate([0, 0, ch_bottom])
                linear_extrude(height = 0.01)
                    rounded_rect_2d(w, l, r);
        } else {
            linear_extrude(height = 0.01)
                rounded_rect_2d(w, l, r);
        }
        if (ch_top > 0) {
            translate([0, 0, h - ch_top])
                linear_extrude(height = 0.01)
                    rounded_rect_2d(w, l, r);
            translate([0, 0, h - 0.01])
                linear_extrude(height = 0.01)
                    rounded_rect_2d(w - 2 * ch_top, l - 2 * ch_top, max(0.5, r - ch_top));
        } else {
            translate([0, 0, h - 0.01])
                linear_extrude(height = 0.01)
                    rounded_rect_2d(w, l, r);
        }
    }
}

module case_body_shell(h, ch_bottom = 0.8, ch_top = 0.8) {
    union() {
        translate([0, neck_y0 / 2, 0])
            chamfered_box(outer_w, neck_y0, h, corner_r, ch_bottom, ch_top);
        translate([0, (neck_y0 - corner_r + outer_l) / 2, 0])
            chamfered_box(neck_w, neck_l + corner_r, h, neck_corner_r, ch_bottom, ch_top);
    }
}

// Bottom enclosure half
module bottom_case() {
    difference() {
        case_body_shell(cavity_top_z, 0.8, 0);

        // Interlocking outer perimeter rebate step (left, rear, right of main body; stops before front neck)
        difference() {
            translate([0, (neck_y0 - 2.0) / 2, cavity_top_z - lip_h])
                linear_extrude(height = lip_h + 0.2)
                    rounded_rect_2d(outer_w + 2.0, neck_y0, corner_r);
            translate([0, outer_l / 2 + lip_w + lip_tol, cavity_top_z - lip_h - 0.1])
                linear_extrude(height = lip_h + 0.4)
                    rounded_rect_2d(outer_w - 2 * (lip_w + lip_tol), outer_l, max(0.6, corner_r - lip_w));
        }

        // Waveshare ESP32-S3-Zero pocket
        translate([-esp_cut_w / 2, esp_y0, esp_floor_z])
            cube([esp_cut_w, esp_l + tol, cavity_top_z - esp_floor_z + 1]);

        // DLTech adapter cavity (tight X clamp; flush open front when front_wall == 0)
        adapter_pocket_l = (front_wall <= 0.01) ? (outer_l + 1.0 - (esp_y1 - 1.5)) : (adapter_y1 - (esp_y1 - 1.5));
        translate([-adapter_cut_w / 2, esp_y1 - 1.5, adapter_floor_z])
            cube([adapter_cut_w, adapter_pocket_l, cavity_top_z - adapter_floor_z + 1]);

        // Optional front collar pass-through + drop-in slot when front_wall > 0
        if (front_wall > 0.01) {
            translate([0, adapter_y1 - 0.5, usb_center_z])
                rotate([-90, 0, 0])
                    linear_extrude(height = front_wall + 2)
                        stadium_2d(usb_plug_w + tol, usb_plug_h + tol);

            translate([-(usb_plug_w + tol) / 2, adapter_y1 - 0.5, usb_center_z])
                cube([usb_plug_w + tol, front_wall + 2, cavity_top_z - usb_center_z + 1]);
        }

        // Cap retention detent grooves on both neck flanks (0.30mm deep, 1.51mm chord width, centered at total_h / 2)
        for (sx = [-1, 1]) {
            translate([sx * (neck_w / 2 + 0.80), outer_l - neck_l / 2, total_h / 2 - 2.0])
                cylinder(d = 2.2, h = 4.0);
        }

        // Subtle side grip flutes strictly between rear and front screw bosses
        for (sx = [-1, 1]) {
            for (gy = [esp_y0 + 3.0 : 3.2 : esp_y1 - 1.0]) {
                translate([sx * (outer_w / 2 + 0.15), gy, 1.8])
                    cylinder(d = 1.0, h = cavity_top_z - 3.2);
            }
        }

        // Keychain / lanyard slot
        translate([0, rear_screw_y, -1])
            linear_extrude(height = cavity_top_z + 2)
                stadium_2d(6.4, 3.0);

        // M2 screw holes (self-tapping pilot or heat-set insert bore)
        for (pos = screw_positions) {
            if (use_heatset_inserts) {
                translate([pos[0], pos[1], max(1.2, cavity_top_z - 3.6)])
                    cylinder(d = 3.2, h = 4.0);
            } else {
                translate([pos[0], pos[1], 1.2])
                    cylinder(d = 1.75, h = cavity_top_z);
            }
        }
    }
}

// Top lid half
module top_lid() {
    tab_bottom_z = usb_center_z + (usb_plug_h + tol) / 2;
    tab_h = cavity_top_z - tab_bottom_z;

    // Co-planar saddles & ribs (zero contact with rear-left C3 ceramic antenna!)
    usb_shell_top_z = esp_floor_z + esp_usb_center_h + 1.65;
    usb_saddle_h = cavity_top_z - usb_shell_top_z;
    pcb_rib_bottom_z = esp_floor_z + esp_pcb_h + 0.25;
    pcb_rib_h = cavity_top_z - pcb_rib_bottom_z;
    crush_rib_w = adapter_w - 2.4;

    difference() {
        union() {
            translate([0, 0, cavity_top_z])
                case_body_shell(top_wall, 0, 0.8);

            // Matching interlocking outer skirt (left, rear, right of main body; stops before front neck)
            translate([0, 0, cavity_top_z - lip_h + 0.05])
                difference() {
                    translate([0, outer_l / 2, 0])
                        linear_extrude(height = lip_h + 0.05)
                            rounded_rect_2d(outer_w, outer_l, corner_r);
                    translate([0, outer_l / 2 + lip_w, -0.1])
                        linear_extrude(height = lip_h + 0.3)
                            rounded_rect_2d(outer_w - 2 * lip_w, outer_l, max(0.6, corner_r - lip_w));
                    // Keep neck shoulder and front zone unobstructed
                    translate([-outer_w / 2 - 1, neck_y0 - 1.2, -0.2])
                        cube([outer_w + 2, outer_l - neck_y0 + 3.0, lip_h + 0.5]);
                }

            // Optional monolithic reinforced front bridge (only when front_wall > 0)
            if (front_wall > 0.01 && tab_h > 0.2) {
                bridge_w = usb_plug_w + tol - 0.3;
                bridge_safe_z = min(cavity_top_z, adapter_floor_z + adapter_h + 0.15);
                translate([-bridge_w / 2, adapter_y1 + 0.05, tab_bottom_z])
                    cube([bridge_w, front_wall - 0.1, tab_h + 0.2]);
                if (cavity_top_z - bridge_safe_z > 0.05) {
                    translate([-bridge_w / 2, adapter_y1 - 2.5, bridge_safe_z])
                        cube([bridge_w, 2.5 + front_wall - 0.05, cavity_top_z - bridge_safe_z + 0.2]);
                }
            }

            // Tapered crush ribs above adapter (0.50mm clearance pocket with 0.40mm conforming ribs)
            if (enable_crush_ribs) {
                for (ry = [adapter_y1 - adapter_l + 3.5, adapter_y1 - 3.5]) {
                    hull() {
                        translate([-crush_rib_w / 2, ry - 0.45, cavity_top_z - 0.01])
                            cube([crush_rib_w, 0.9, 0.21]);
                        translate([-crush_rib_w / 2, ry - 0.175, cavity_top_z - 0.40])
                            cube([crush_rib_w, 0.35, 0.01]);
                    }
                }
            }

            // ESP32 stainless USB-C shell hold-down saddle (clear of LED & buttons)
            if (usb_saddle_h > 0.3) {
                translate([-3.8, esp_y1 - 6.2, usb_shell_top_z])
                    cube([7.6, 5.4, usb_saddle_h + 0.2]);
            }

            // Antenna-safe PCB hold-down ribs (right perimeter + rear-right corner only)
            if (pcb_rib_h > 0.3) {
                // Right edge longitudinal rib (away from rear-left C3 antenna)
                translate([esp_w / 2 - 2.2, esp_y0 + 1.5, pcb_rib_bottom_z])
                    cube([1.8, 10.0, pcb_rib_h + 0.2]);
                // Rear-right corner pad (x > +2.0mm, C3 antenna is on rear-left x < -2.0mm)
                translate([2.5, esp_y0 + 0.5, pcb_rib_bottom_z])
                    cube([esp_w / 2 - 3.0, 2.2, pcb_rib_h + 0.2]);
            }
        }

        // Keychain / lanyard slot
        translate([0, rear_screw_y, cavity_top_z - 1])
            linear_extrude(height = top_wall + 2)
                stadium_2d(6.4, 3.0);

        // WS2812 RGB LED hole (sized for 1.75mm clear filament light pipe)
        if (enable_led_hole) {
            translate([led_x, esp_y0 + led_y_from_rear, cavity_top_z - 0.5])
                cylinder(d = 1.9, h = top_wall + 1.0);
            translate([led_x, esp_y0 + led_y_from_rear, total_h - 0.6])
                cylinder(d1 = 1.9, d2 = 2.9, h = 0.65);
        }

        // Recessed BOOT & RESET pinholes
        if (enable_boot_holes) {
            for (bx = [boot_x, reset_x]) {
                by = (bx == boot_x) ? boot_y_from_rear : reset_y_from_rear;
                translate([bx, esp_y0 + by, cavity_top_z - 0.5])
                    cylinder(d = 1.9, h = top_wall + 1.0);
                translate([bx, esp_y0 + by, total_h - 0.6])
                    cylinder(d1 = 1.9, d2 = 2.9, h = 0.65);
            }
        }

        // Subtle engraved GHOST emblem (between rear lanyard and front controls)
        if (enable_logo) {
            translate([0, esp_y0 + 6.2, total_h - 0.4])
                linear_extrude(height = 0.5)
                    ghost_silhouette_2d(1.1);
        }

        // M2 clearance & flush countersink bores
        for (pos = screw_positions) {
            translate([pos[0], pos[1], cavity_top_z - 1])
                cylinder(d = 2.3, h = top_wall + 2);
            translate([pos[0], pos[1], total_h - 1.1])
                cylinder(d1 = 2.3, d2 = 4.0, h = 1.15);
        }
    }
}

// Protective body-mounted USB-C cap (reversible, zero contact with metal USB-C plug)
module usb_cap() {
    difference() {
        chamfered_box(cap_outer_w, cap_outer_h, cap_l, corner_r, 0.8, 0.4);

        // Main pocket sliding over stepped front neck
        translate([0, 0, cap_tip])
            linear_extrude(height = cap_l - cap_tip + 1)
                rounded_rect_2d(cap_inner_w, cap_inner_h, neck_corner_r + cap_tol);

        // Lead-in chamfer for effortless blind capping
        hull() {
            translate([0, 0, cap_l - 0.9])
                linear_extrude(height = 0.01)
                    rounded_rect_2d(cap_inner_w, cap_inner_h, neck_corner_r + cap_tol);
            translate([0, 0, cap_l + 0.1])
                linear_extrude(height = 0.01)
                    rounded_rect_2d(cap_inner_w + 0.9, cap_inner_h + 0.9, neck_corner_r + cap_tol + 0.45);
        }

        // Lanyard / tether eyelet
        translate([0, 0, cap_tip / 2])
            rotate([90, 0, 0])
                cylinder(d = 2.6, h = cap_outer_h + 2, center = true);
    }

    // 45-deg-safe ramped detent bumps: exact 0.18mm net engagement per side into 0.30mm neck groove
    detent_engage = 0.18;
    bump_protrusion = cap_tol + detent_engage;
    for (sx = [-1, 1]) {
        hull() {
            translate([sx * (cap_inner_w / 2 + 0.05), 0, cap_l - neck_l / 2])
                cube([0.1, 3.6, 2.0], center = true);
            translate([sx * (cap_inner_w / 2 - bump_protrusion), 0, cap_l - neck_l / 2])
                cube([0.05, 3.0, 0.8], center = true);
        }
    }
}

// Build plate / assembly selection
if (part == "all") {
    bottom_case();
    translate([outer_w + 6, 0, total_h])
        rotate([0, 180, 0])
            top_lid();
    translate([-(outer_w / 2 + cap_outer_w / 2 + 6), cap_outer_h / 2 + 4, 0])
        usb_cap();
} else if (part == "bottom") {
    bottom_case();
} else if (part == "top") {
    translate([0, 0, total_h])
        rotate([0, 180, 0])
            top_lid();
} else if (part == "cap") {
    usb_cap();
} else if (part == "assembled") {
    bottom_case();
    color("steelblue", 0.55) top_lid();
    color("coral", 0.8)
        translate([0, neck_y0 + cap_l + 3.0, total_h / 2])
            rotate([90, 0, 0])
                usb_cap();
}
