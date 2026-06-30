module Test

using FileIO
using DeviceLayout, DeviceLayout.SchematicDrivenLayout, DeviceLayout.PreferredUnits
import ..MyPDK
import ..MyPDK: LayerVocabulary, L1_TARGET, my_launch!, my_add_bridges!
using ..MyPDK.ReadoutResonators, ..MyPDK.Transmons
import DeviceLayout: uconvert
import Unitful: ustrip
import DeviceLayout: flushtop, flushleft, flushright, below, above

# ============================================================
# Right/below Π capacitor + claw-aligned blue-bar-adjacent symmetric λ/2 CPW meander + built-in bottom claw readout with blue hook attached
# ============================================================
# This version intentionally DOES NOT draw the resonator meander from
# Rectangle(...) blocks.  The λ/2 section is a DeviceLayout Path using
# Paths.SimpleCPW, so the turns are curved.
#
# Geometry intent:
#   cross/claw hook -- flat CPW lead -- curved meander -- flat CPW output
#                 \-- blue ㄱ bridge -- Π capacitor
#
# λ/2 starting point:
#   lambda2_total_length = 11900 µm
# This corresponds approximately to a 5 GHz half-wave line for an effective
# dielectric constant around 6.35.  Tune this after EM/eigenmode simulation.
#
# CPW starting point:
#   cpw_width = 10 µm, cpw_gap = 6 µm
# This is a reasonable ~50 Ω starting geometry on Si/sapphire-like substrates.
# ============================================================

# Robust wrapper because some DeviceLayout versions use turn!(p, r, θ, style),
# while others use turn!(p, θ, r, style).
function _dl_turn!(p::Path, radius, angle, style)
    try
        return turn!(p, radius, angle, style)
    catch e1
        try
            return turn!(p, angle, radius, style)
        catch
            throw(e1)
        end
    end
end

# Render wrapper for different DeviceLayout versions.
function _dl_render_path!(cs::CoordinateSystem, p::Path)
    try
        return render!(cs, p)
    catch e1
        try
            return render!(cs, p, LayerVocabulary.METAL_NEGATIVE)
        catch
            throw(e1)
        end
    end
end

# Dumbbell-style air-bridge helper.  This keeps bridge placement local to the
# manually drawn CPW paths and does not change the CPW geometry itself.
#
# Geometry follows the DSK/FUN11 dumbbell bridge convention visible in KLayout:
# two landing pads in the ground planes connected by a narrow bridge strap.
# The landing pads start 2.5 µm away from the CPW gap edge.  The bridge is
# intentionally drawn on layer 31/0, not the older/default bridge layer.
const AIRBRIDGE_LAYER = GDSMeta(31, 0)
const AIRBRIDGE_BOX_LAYER = GDSMeta(30, 0)
const AIRBRIDGE_INFO_LAYER = GDSMeta(98, 0)  # auxiliary layer for 13.5 µm square landing-pad markers

function _dl_dumbbell_bridge_geometry(signal_width, gap_width;
    gap_to_pad = 2.25µm,
    pad_size = 11µm,
    pad_width = pad_size,
    strap_width = 5µm,
    layer = AIRBRIDGE_LAYER,
    box_layer = AIRBRIDGE_BOX_LAYER,
    info_layer = AIRBRIDGE_INFO_LAYER,
    box_size = 8µm,
    box_width = box_size,
    info_box_size = 11µm,
    info_box_width = info_box_size,
)
    bridge_cell = Cell(
        "dumbbell_airbridge_w$(ustrip(uconvert(µm, signal_width)))_g$(ustrip(uconvert(µm, gap_width)))",
        nm,
    )

    # Local x is along the CPW path.  Local y is transverse to the CPW.
    # The CPW center conductor occupies |y| < signal_width/2; the gaps extend
    # another gap_width on each side.  Each landing pad begins gap_to_pad away
    # from the outside edge of the gap.
    y_pad_inner = signal_width / 2 + gap_width + gap_to_pad
    y_pad_outer = y_pad_inner + pad_width

    strap = Rectangle(strap_width, 2 * y_pad_outer) +
             Point(-strap_width / 2, -y_pad_outer)
    top_pad = Rectangle(pad_size, pad_width) +
              Point(-pad_size / 2, y_pad_inner)
    bottom_pad = Rectangle(pad_size, pad_width) +
                 Point(-pad_size / 2, -y_pad_outer)

    dumbbell_footprint = union2d([strap, top_pad, bottom_pad])

    # Layer 31/0: full dumbbell bridge metal.
    render!(bridge_cell, dumbbell_footprint, layer)

    # Layer 30/0: marker boxes centered in the two square landing pads.
    # For feedline/meander bridges this can be 10 µm long × 10.5 µm wide.
    # These boxes are added only to the air-bridge cell; no CPW/device geometry is changed.
    top_box = Rectangle(box_size, box_width) +
              Point(-box_size / 2, y_pad_inner + pad_width / 2 - box_width / 2)
    bottom_box = Rectangle(box_size, box_width) +
                 Point(-box_size / 2, -y_pad_outer + pad_width / 2 - box_width / 2)
    render!(bridge_cell, union2d([top_box, bottom_box]), box_layer)

    # Layer 98/0: 13.5 µm × 13.5 µm square markers centered on the same
    # landing-pad locations as layer 30/0.  This intentionally does NOT cover
    # the narrow strap or the whole dumbbell footprint.
    top_info_box = Rectangle(info_box_size, info_box_width) +
                   Point(-info_box_size / 2, y_pad_inner + pad_width / 2 - info_box_width / 2)
    bottom_info_box = Rectangle(info_box_size, info_box_width) +
                      Point(-info_box_size / 2, -y_pad_outer + pad_width / 2 - info_box_width / 2)
    render!(bridge_cell, union2d([top_info_box, bottom_info_box]), info_layer)

    return bridge_cell
end

function _dl_add_air_bridges!(p::Path, signal_width, gap_width;
    leading_margin = 25µm,
    trailing_margin = 25µm,
    spacing = 40µm,
)
    bridge_style = _dl_dumbbell_bridge_geometry(signal_width, gap_width)
    return my_add_bridges!(
        p,
        bridge_style;
        leading_margin = leading_margin,
        trailing_margin = trailing_margin,
        spacing = spacing,
    )
end


# Separate bridge helper for feedline and resonator meanders only.
# Flux/DC bridge geometry is intentionally left unchanged.
function _dl_add_feedline_meander_air_bridges!(p::Path, signal_width, gap_width;
    leading_margin = 25µm,
    trailing_margin = 25µm,
    spacing = 40µm,
)
    bridge_style = _dl_dumbbell_bridge_geometry(
        signal_width,
        gap_width;
        gap_to_pad = 2.25µm,
        pad_size = 13.5µm,
        pad_width = 13µm,
        strap_width = 7.5µm,
        box_size = 10.5µm,
        box_width = 10µm,
        info_box_size = 13.5µm,
        info_box_width = 13µm,
    )
    return my_add_bridges!(
        p,
        bridge_style;
        leading_margin = leading_margin,
        trailing_margin = trailing_margin,
        spacing = spacing,
    )
end



# ------------------------------------------------------------
# DSK/JJ-readout-capacitor style flux-line end.
# Visual geometry: CPW stem ending in a perpendicular T-cap.
# The dimensions follow JosephsonJunctionReadoutCapacitor defaults:
#   signal_width = 2 µm, gap_width = 2 µm, plate_width = 23.74 µm,
#   tail_length  = 3.3 µm.
# direction = :down means the line comes from above and terminates at y_end.
# direction = :up   means the line comes from below and terminates at y_end.
# ------------------------------------------------------------
function _draw_fluxline_Tcap!(cs::CoordinateSystem;
    name::String = "fluxline_Tcap",
    x = 0µm,
    y_end = 0µm,
    stem_length = 800µm,
    signal_width = 2µm,
    gap_width = 2µm,
    plate_width = 118µm,
    tail_length = 3.3µm,
    head_thickness = gap_width + tail_length,  # kept for backward compatibility; not used directly
    direction::Symbol = :down,
    include_launcher = true,
    launch_trace = 10µm,
    launch_gap = 6µm,
    launch_lead_length = 180µm,
    launcher_x_offset = 0µm,
)
    # This is NOT a solid rectangular T.
    # It is the same path topology as JosephsonJunctionReadoutCapacitor:
    #   no-render gap -> wide plate -> small gap/arm/tail structure -> CPW line.
    # That gives the visible gap + small arm next to the wide T plate, instead
    # of the previous solid bar touching the CPW stem.
    #
    # Local +x points from the SQUID side toward the bond-pad/flux-line side.
    # For the qubit line, local +x is global +y, so the line comes from above.
    # For the TC line, local +x is global -y, so the line comes from below.
    α = direction == :down ? 90° : direction == :up ? -90° : error("direction must be :down or :up")

    pres = Path(
        Point(x, y_end);
        α0 = α,
        name = name * "_jjrc_style",
        metadata = LayerVocabulary.METAL_NEGATIVE,
    )

    # Copied intentionally from JosephsonJunctionReadoutCapacitor geometry,
    # but with `plate_width` allowed to be long enough to span the SQUID loop.
    qubit_gap = gap_width
    length = stem_length

    straight!(pres, qubit_gap, DeviceLayout.Paths.NoRender())
    straight!(pres, gap_width, DeviceLayout.Paths.Trace(plate_width))
    turn!(pres, -π / 2, signal_width / 2, DeviceLayout.Paths.NoRender())
    straight!(pres, gap_width, DeviceLayout.Paths.Trace(signal_width))
    turn!(pres, π, 0µm, DeviceLayout.Paths.NoRender())
    straight!(pres, gap_width, DeviceLayout.Paths.NoRender())
    turn!(pres, -π / 2, signal_width / 2, DeviceLayout.Paths.NoRender())

    if gap_width > signal_width
        straight!(pres, gap_width / 2 - signal_width / 2, DeviceLayout.Paths.NoRender())
    elseif gap_width < signal_width
        turn!(pres, π, 0µm, DeviceLayout.Paths.NoRender())
        straight!(pres, signal_width / 2 - gap_width / 2, DeviceLayout.Paths.NoRender())
        turn!(pres, π, 0µm, DeviceLayout.Paths.NoRender())
    end

    turn!(pres, π / 2, signal_width / 2, DeviceLayout.Paths.NoRender())
    straight!(pres, tail_length + gap_width, DeviceLayout.Paths.Trace(gap_width))
    turn!(pres, π, 0µm, DeviceLayout.Paths.NoRender())
    straight!(pres, tail_length + signal_width + 2 * gap_width, DeviceLayout.Paths.NoRender())
    turn!(pres, π, 0µm, DeviceLayout.Paths.NoRender())
    straight!(pres, gap_width, DeviceLayout.Paths.Trace(gap_width))

    if signal_width > gap_width
        straight!(pres, signal_width / 2 - gap_width / 2, DeviceLayout.Paths.NoRender())
    elseif gap_width < signal_width
        turn!(pres, π, 0µm, DeviceLayout.Paths.NoRender())
        straight!(pres, gap_width / 2 - signal_width / 2, DeviceLayout.Paths.NoRender())
        turn!(pres, π, 0µm, DeviceLayout.Paths.NoRender())
    end

    turn!(pres, -π / 2, gap_width / 2, DeviceLayout.Paths.NoRender())
    straight!(pres, length, DeviceLayout.Paths.SimpleCPW(signal_width, gap_width))

    _dl_add_air_bridges!(pres, signal_width, gap_width; leading_margin = 40µm, trailing_margin = 40µm, spacing = 40µm)
    render!(cs, pres, LayerVocabulary.METAL_NEGATIVE)

    # Add a bond-pad launcher at the far end of the flux line.
    #
    # Built-in-launcher version, same idea as the global feedline launcher:
    #   my_launch!() -> straight CPW continuation.
    #
    # IMPORTANT CHANGE:
    # Do NOT launch as 10/6 and then abruptly draw a 2/2 line through it.
    # Instead, ask my_launch! to end directly in the same CPW dimensions as
    # the flux line: signal_width/gap_width = 2/2 by default.
    # This removes the artificial thin-line penetration inside the launcher.
    if include_launcher
        # Move the built-in launcher end back from the separately drawn 2/2 flux stem.
        #
        # For unshifted vertical launchers, keep the 8 µm backoff that removed
        # the small visual overlap in KLayout.  For intentionally shifted
        # launchers, use 0 µm so the launcher moves ONLY in x, not downward/upward.
        #
        #   launcher_x_offset = 0µm   -> use 8 µm visual-overlap correction
        #   launcher_x_offset ≠ 0µm   -> use 0 µm y-shift; connector handles x shift
        launcher_to_stem_gap = launcher_x_offset == 0µm ? 8µm : 0µm

        # Radius for the smooth CPW jog when the launcher is shifted in x.
        # Use a large radius so the TC flux line looks like the smooth DSK routes.
        # For 180 µm x-offset this gives R≈80 µm and only a short middle straight.
        launcher_jog_radius = 80µm

        # Place the launcher by its TRUE internal end point.
        # Previous versions put the launcher start at
        #     y_end ± (stem_length + launch_lead_length)
        # but my_launch! itself has a finite internal length.  Then the flux CPW
        # was drawn from the middle/inside of the launcher taper, which looked like
        # a penetration.  Here we first measure the advance of my_launch!, then
        # shift the launcher start so the END of the built-in launcher/neck lands
        # exactly at the end of the separately drawn 2/2 flux stem.

        function _my_launch_advance_y(α_launch)
            p_tmp = Path(
                Point(0µm, 0µm);
                α0 = α_launch,
                name = name * "_tmp_measure_launch",
                metadata = LayerVocabulary.METAL_NEGATIVE,
            )
            my_launch!(p_tmp, trace1 = signal_width, gap1 = gap_width)
            pt = p1(p_tmp.nodes[end].seg)
            return abs(pt[2])
        end

        if direction == :down
            α_launch = -90°
            launch_len = _my_launch_advance_y(α_launch)
            y_stem_end = y_end + stem_length
            x_launch = x + launcher_x_offset

            if launcher_x_offset != 0µm
                # X-shifted TOP launcher: keep the original vertical flux stem fixed,
                # move only the launcher in x, and connect smoothly with
                # vertical -> 45° diagonal -> vertical.
                #
                # The previous version stopped on the diagonal.  That produced a
                # sharp/bad-looking diagonal-to-vertical junction at the fixed stem.
                top_diag_first_vertical = 80µm
                top_diag_final_vertical = 20µm
                top_diag_R = min(abs(launcher_x_offset) / 4, launcher_jog_radius)

                # Two 45° bends plus one diagonal section produce the required x shift.
                top_diag_x = max(abs(launcher_x_offset) -
                                 2 * top_diag_R * (1 - cos(π/4)), 0µm)
                top_diag_L = sqrt(2) * top_diag_x

                # Total vertical distance from launcher end to stem end.
                top_diag_total_y = top_diag_first_vertical +
                                   2 * top_diag_R * sin(π/4) +
                                   top_diag_x +
                                   top_diag_final_vertical
                y_launch_end = y_stem_end + top_diag_total_y

                p_launch = Path(
                    Point(x_launch, y_launch_end + launch_len);
                    α0 = α_launch,
                    name = name * "_launcher_top_builtin_diagonal",
                    metadata = LayerVocabulary.METAL_NEGATIVE,
                )
                my_launch!(p_launch, trace1 = signal_width, gap1 = gap_width)
                # Removed: no air bridges inside built-in launch pads
                # _dl_add_air_bridges!(p_launch, signal_width, gap_width; leading_margin = 40µm, trailing_margin = 25µm, spacing = 40µm)
                _dl_render_path!(cs, p_launch)

                p_conn = Path(
                    Point(x_launch, y_launch_end);
                    α0 = -90°,
                    name = name * "_launcher_top_smooth_diagonal_connector",
                    metadata = LayerVocabulary.METAL_NEGATIVE,
                )
                straight!(p_conn, top_diag_first_vertical, DeviceLayout.Paths.SimpleCPW(signal_width, gap_width))
                if launcher_x_offset > 0µm
                    # Launcher is to the right of the fixed stem: down -> down-left -> down.
                    _dl_turn!(p_conn, top_diag_R, -π/4, DeviceLayout.Paths.SimpleCPW(signal_width, gap_width))
                    straight!(p_conn, top_diag_L, DeviceLayout.Paths.SimpleCPW(signal_width, gap_width))
                    _dl_turn!(p_conn, top_diag_R, π/4, DeviceLayout.Paths.SimpleCPW(signal_width, gap_width))
                else
                    # Launcher is to the left of the fixed stem: down -> down-right -> down.
                    _dl_turn!(p_conn, top_diag_R, π/4, DeviceLayout.Paths.SimpleCPW(signal_width, gap_width))
                    straight!(p_conn, top_diag_L, DeviceLayout.Paths.SimpleCPW(signal_width, gap_width))
                    _dl_turn!(p_conn, top_diag_R, -π/4, DeviceLayout.Paths.SimpleCPW(signal_width, gap_width))
                end
                straight!(p_conn, top_diag_final_vertical, DeviceLayout.Paths.SimpleCPW(signal_width, gap_width))
                _dl_add_air_bridges!(p_conn, signal_width, gap_width; leading_margin = 25µm, trailing_margin = 25µm, spacing = 40µm)
                _dl_render_path!(cs, p_conn)
            else
                # Unshifted top launcher: keep the existing clean butt-connected launcher.
                p_launch = Path(
                    Point(x_launch, y_stem_end + launcher_to_stem_gap + launch_len);
                    α0 = α_launch,
                    name = name * "_launcher_top_builtin_butt",
                    metadata = LayerVocabulary.METAL_NEGATIVE,
                )
                my_launch!(p_launch, trace1 = signal_width, gap1 = gap_width)
                # Removed: no air bridges inside built-in launch pads
                # _dl_add_air_bridges!(p_launch, signal_width, gap_width; leading_margin = 40µm, trailing_margin = 25µm, spacing = 40µm)
                _dl_render_path!(cs, p_launch)
            end
        else
            α_launch = 90°
            launch_len = _my_launch_advance_y(α_launch)
            y_stem_end = y_end - stem_length
            x_launch = x + launcher_x_offset

            # For an x-shifted bottom TC launcher, place the built-in
            # launcher lower and connect back to the fixed vertical TC flux stem
            # using a DSK-like diagonal segment.  The connector ENDS diagonally
            # at the stem rather than making a 90-degree/horizontal jog.
            if launcher_x_offset != 0µm
                # X-shifted BOTTOM launcher: use a smooth
                # vertical -> 45° diagonal -> vertical connection to the fixed stem.
                # This removes the sharp diagonal-to-vertical kink near the SQUID.
                tc_diag_first_vertical = 80µm
                tc_diag_final_vertical = 20µm
                tc_diag_R = min(abs(launcher_x_offset) / 4, launcher_jog_radius)

                # Two 45° bends plus one diagonal section produce the required x shift.
                tc_diag_x = max(abs(launcher_x_offset) -
                                2 * tc_diag_R * (1 - cos(π/4)), 0µm)
                tc_diag_L = sqrt(2) * tc_diag_x

                # Total vertical distance from launcher end to stem end.
                tc_diag_total_y = tc_diag_first_vertical +
                                  2 * tc_diag_R * sin(π/4) +
                                  tc_diag_x +
                                  tc_diag_final_vertical
                y_launch_end = y_stem_end - tc_diag_total_y

                p_launch = Path(
                    Point(x_launch, y_launch_end - launch_len);
                    α0 = α_launch,
                    name = name * "_launcher_bottom_builtin_diagonal",
                    metadata = LayerVocabulary.METAL_NEGATIVE,
                )
                my_launch!(p_launch, trace1 = signal_width, gap1 = gap_width)
                # Removed: no air bridges inside built-in launch pads
                # _dl_add_air_bridges!(p_launch, signal_width, gap_width; leading_margin = 40µm, trailing_margin = 25µm, spacing = 40µm)
                _dl_render_path!(cs, p_launch)

                p_conn = Path(
                    Point(x_launch, y_launch_end);
                    α0 = 90°,
                    name = name * "_launcher_bottom_smooth_diagonal_connector",
                    metadata = LayerVocabulary.METAL_NEGATIVE,
                )
                straight!(p_conn, tc_diag_first_vertical, DeviceLayout.Paths.SimpleCPW(signal_width, gap_width))
                if launcher_x_offset > 0µm
                    # Launcher is to the right of the fixed stem: up -> up-left -> up.
                    _dl_turn!(p_conn, tc_diag_R, π/4, DeviceLayout.Paths.SimpleCPW(signal_width, gap_width))
                    straight!(p_conn, tc_diag_L, DeviceLayout.Paths.SimpleCPW(signal_width, gap_width))
                    _dl_turn!(p_conn, tc_diag_R, -π/4, DeviceLayout.Paths.SimpleCPW(signal_width, gap_width))
                else
                    # Launcher is to the left of the fixed stem: up -> up-right -> up.
                    _dl_turn!(p_conn, tc_diag_R, -π/4, DeviceLayout.Paths.SimpleCPW(signal_width, gap_width))
                    straight!(p_conn, tc_diag_L, DeviceLayout.Paths.SimpleCPW(signal_width, gap_width))
                    _dl_turn!(p_conn, tc_diag_R, π/4, DeviceLayout.Paths.SimpleCPW(signal_width, gap_width))
                end
                straight!(p_conn, tc_diag_final_vertical, DeviceLayout.Paths.SimpleCPW(signal_width, gap_width))
                _dl_add_air_bridges!(p_conn, signal_width, gap_width; leading_margin = 25µm, trailing_margin = 25µm, spacing = 40µm)
                _dl_render_path!(cs, p_conn)
            else
                # Unshifted bottom launcher: keep the existing clean butt-connected launcher.
                p_launch = Path(
                    Point(x_launch, y_stem_end - launcher_to_stem_gap - launch_len);
                    α0 = α_launch,
                    name = name * "_launcher_bottom_builtin_butt",
                    metadata = LayerVocabulary.METAL_NEGATIVE,
                )
                my_launch!(p_launch, trace1 = signal_width, gap1 = gap_width)
                # Removed: no air bridges inside built-in launch pads
                # _dl_add_air_bridges!(p_launch, signal_width, gap_width; leading_margin = 40µm, trailing_margin = 25µm, spacing = 40µm)
                _dl_render_path!(cs, p_launch)
            end
        end
    end
end

# ------------------------------------------------------------
# SQUID/JJ starting dimensions from the requested table.
# JosephsonJunction is parameterized by junction width and length,
# so width = target_area / junction_length.
# ------------------------------------------------------------
const SQUID_JJ_LENGTH = 1.36µm
const SQUID_JJ_GAP = 0.14µm

const QUBIT_JJ_LARGE_WIDTH = 0.288µm   # 0.0576 µm² / 0.2 µm
const QUBIT_JJ_SMALL_WIDTH = 0.106µm   # 0.0212 µm² / 0.2 µm

const TC_JJ_LARGE_WIDTH = 0.396µm      # 0.0791 µm² / 0.2 µm
const TC_JJ_SMALL_WIDTH = 0.135µm      # 0.0269 µm² / 0.2 µm

@compdef struct RightPIWithBlueBarAdjacentSymmetricLambda2Meander <: Component
    name = "right_pi_with_blue_bar_adjacent_symmetric_lambda2_meander"

    # Π geometry, same naming convention as ClawedMeanderingReadout
    w_shield = 6µm
    w_claw = 24µm
    l_claw = 80µm
    claw_gap = pi_claw_gap
    w_grasp = 100µm
    pi_width = 400µm

    # Position of Π top-bar center relative to fused cross/claw hook.
    pi_dx = 2*qubit.arm_length + qubit_signal_width + 2*qubit_signal_gap + pi_claw_gap + 64µm
    pi_dy = -qubit_signal_width/2 - qubit_signal_gap - pi_claw_gap - 4µm

    # Existing ㄱ-shaped bridge from cross/claw hook to Π top bar.
    bridge_width = 12µm
    bridge_overlap_pi = 8µm
    show_bridge_debug_layer = false
    render_real_bridge = false
    hook_direction = π

    # λ/2 CPW meander parameters.
    # These are the main knobs for your right-side resonator.
    lambda2_total_length = 11360µm
    cpw_width = 10µm
    cpw_gap = 6µm
    blue_bar_length = 664µm        # box right edge / meander start; gives 400 µm blue bar before 160×24 boxcap
    meander_input_stub = 180µm     # real flat CPW section after blue bar before first bend
    output_flat_length = 180µm     # matching flat extension after the meander
    bend_radius = 80µm
    n_meander_turns = 9            # ODD turn count gives left/right symmetric end half-runs
    meander_overlap_pi = 20µm     # overlap into Π top-bar metal for continuous center conductor

    # Blue buffer/debug layer for the claw-to-meander flat connection.
    # The actual CPW meander starts AFTER this blue bar, so the blue layer
    # is adjacent to the meander rather than drawn underneath/overlapping it.
    show_meander_connection_buffer = true
    buffer_layer = GDSMeta(220, 0)
    buffer_width = 12µm          # blue center bridge; intentionally narrower than CPW gap-to-gap width

    # Floating box capacitor inserted between the cross/claw hook and the λ/2 meander.
    # In this METAL_NEGATIVE mask convention, the 160 µm × 24 µm metal island
    # should be left EMPTY/white.  Only the surrounding 24 µm clearance is drawn.
    show_box_capacitor = true
    boxcap_metal_length = 246µm
    boxcap_metal_width = 10µm
    boxcap_gap = 24µm
    boxcap_touch_meander_gap = true  # outer gap right edge touches the meander start at x = blue_bar_length
    boxcap_open_to_meander = true   # remove the right-side gap wall along the 24 µm center conductor
    boxcap_cpw_gap_notch_length = 24µm  # extend the two CPW gaps slightly into the box, as in the detailed target image

    # The CPW itself is rendered on METAL_NEGATIVE through Paths.SimpleCPW.
    show_lambda2_meander = true  # if false, keep PI/claw structure but suppress the 5 GHz λ/2 bus

    # TC flux-bias line using DSK/JosephsonJunctionReadoutCapacitor-like T end.
    show_tc_fluxline = true
    tc_flux_signal_width = 2µm
    tc_flux_gap_width = 2µm
    tc_flux_plate_width = 23µm   # jj_spacing(13µm) + 10µm; do not use comp in field defaults
    tc_flux_tail_length = 3.3µm
    tc_flux_stem_length = 49.721µm
    tc_flux_gap_to_squid = 29µm
    tc_flux_x_offset = 0µm
    tc_flux_include_launcher = true
    tc_flux_launch_trace = 10µm
    tc_flux_launch_gap = 6µm
    tc_flux_launch_lead_length = 180µm
    tc_flux_launcher_x_offset = 180µm  # move bottom TC flux launcher right; stem stays fixed
end

function SchematicDrivenLayout.hooks(comp::RightPIWithBlueBarAdjacentSymmetricLambda2Meander)
    # Hook is still the start point of the ㄱ-shaped bridge.
    blue_bridge = PointHook(Point(0µm, 0µm), comp.hook_direction)

    # Extra hook for a BUILT-IN ClawedMeanderingReadout placed below the Π capacitor.
    # This hook is on the BOTTOM of the RIGHT Π leg, so the readout claw couples
    # directly to that leg instead of starting from the open center of the Π.
    pi_center_x = comp.pi_dx
    pi_center_y = comp.pi_dy
    pi_left = pi_center_x - comp.pi_width/2
    pi_right = pi_center_x + comp.pi_width/2
    pi_bar_bottom = pi_center_y - comp.w_claw
    pi_leg_bottom = pi_bar_bottom - comp.l_claw
    right_leg_center_x = pi_right - comp.w_claw/2

    # IMPORTANT: ClawedMeanderingReadout's :qubit hook is not a metal-edge hook;
    # it is the target point around which the built-in claw is placed.
    # If this hook is exactly at pi_leg_bottom, the built-in claw overlaps the Π leg.
    # Push the hook downward by one claw length + gap so the claw sits below the leg
    # and couples capacitively instead of being drawn on top of the Π metal.
    # Put the built-in readout claw close enough that the blue hook/selection box
    # touches the Π right leg.  The previous file used an extra 12 µm clearance,
    # which made the claw visually too far from the capacitor.
    readout_claw_length = 55µm
    bottom_right_leg_claw = PointHook(
        Point(right_leg_center_x, pi_leg_bottom - comp.claw_gap),
        π/2,   # keep the built-in ClawedMeanderingReadout extending downward
    )

    # Vertical tunable-coupler SQUID hooks on the PI capacitor.
    # The two JJs are placed side-by-side across the horizontal PI gap,
    # matching the blue vertical-JJ location in the screenshot.
    # No wrapper rotation is used; the standard JosephsonJunction is fused
    # to vertical PointHooks.
    tc_gap_center_y = pi_bar_bottom - comp.claw_gap/2 + 10µm  # moved upward to center the JJs in the PI gap
    tc_jj_spacing = 13µm
    tc_jj_large = PointHook(
        Point(pi_center_x - tc_jj_spacing/2, tc_gap_center_y + 2µm),
        90°,
    )
    tc_jj_small = PointHook(
        Point(pi_center_x + tc_jj_spacing/2, tc_gap_center_y + 2µm),
        90°,
    )

    return (; blue_bridge, qubit = blue_bridge, bottom_right_leg_claw, tc_jj_large, tc_jj_small)
end

# ------------------------------------------------------------
# Anchor component for moving the qubit SQUID from the built-in
# side JJ location to the TOP of the CrossQubit.
#
# This component draws no metal. It only provides two horizontal
# JJ hooks.  It is fused to the CrossQubit :claw hook using the
# same reference direction as the PI component, then the two
# JosephsonJunction components are fused to :q_jj_large/:q_jj_small.
#
# No whole-cell rotation or wrapper rotation is used here.  The
# 90-degree change is implemented by rebuilding the hook directions
# and offsets directly.
# ------------------------------------------------------------
@compdef struct QubitTopSQUIDHooks <: Component
    name = "qubit_top_squid_hooks"

    # Reference hook coincides with CrossQubit :claw.
    ref_direction = π

    # Position of the top SQUID center relative to the CrossQubit :claw hook.
    # Tune these two numbers if you want the SQUID exactly centered on the top gap.
    # Numeric default; do not reference `comp` here because this is a component field default.
    top_center_dx = 176µm
    top_center_dy = 164µm

    # After rotating the previous side SQUID by 90 degrees, the two JJs
    # are horizontal and separated vertically.
    jj_spacing = 13µm

    # Flux-bias line using DSK/JosephsonJunctionReadoutCapacitor-like T end.
    show_fluxline = true
    flux_signal_width = 2µm
    flux_gap_width = 2µm
    flux_plate_width = 23µm      # jj_spacing(13µm) + 10µm; do not use comp in field defaults
    flux_tail_length = 3.3µm
    flux_stem_length = 2300.726µm
    flux_gap_to_squid = 5µm
    flux_x_offset = 0µm
    flux_include_launcher = true
    flux_launch_trace = 10µm
    flux_launch_gap = 6µm
    flux_launch_lead_length = 180µm
    flux_launcher_x_offset = -420µm  # move top qubit-flux launcher left by 420 µm; stem stays fixed

    # Optional extra DC line for the qubit.
    # This is a separate built-in-launcher CPW line.  It starts from a launcher
    # shifted to the right of the qubit flux launcher and smoothly jogs back to
    # the qubit/SQUID area.  The existing qubit flux line is not moved.
    show_dc_line = true
    dc_signal_width = 5µm
    dc_gap_width = 3µm
    dc_launcher_x_offset = 500µm
    dc_launcher_y_gap_correction = 8µm

    # Global box parameters used to place the DC launcher at
    # y = layout_box_center_y + substrate_y/2 - 100µm.
    # These are component fields because _geometry! cannot see local variables
    # from _build_half_cell directly.
    substrate_y = 5mm
    layout_box_center_y = 868µm

    dc_jog_radius = 80µm
    dc_first_vertical = 2493µm
    dc_target_x_offset = 35µm
    dc_target_y_offset = 90µm      # used only as approximate target height for diagonal endpoint
    dc_end_gap = 3µm              # capacitive open gap at the DC line end; gap uses 5 µm center + 3 µm gaps
end

function SchematicDrivenLayout.hooks(comp::QubitTopSQUIDHooks)
    qubit_claw = PointHook(Point(0µm, 0µm), comp.ref_direction)

    q_jj_large = PointHook(
        Point(comp.top_center_dx - comp.jj_spacing/2, comp.top_center_dy),
        90°,
    )
    q_jj_small = PointHook(
        Point(comp.top_center_dx + comp.jj_spacing/2, comp.top_center_dy),
        90°,
    )

    return (; qubit_claw, q_jj_large, q_jj_small)
end

function SchematicDrivenLayout._geometry!(cs::CoordinateSystem, comp::QubitTopSQUIDHooks)
    if comp.show_fluxline
        # Qubit: flux line comes from above and ends in a horizontal T-cap
        # above the top SQUID, matching the user's rotated sketch.
        _draw_fluxline_Tcap!(cs;
            name = "qubit_fluxline_Tcap",
            x = comp.top_center_dx + comp.flux_x_offset,
            y_end = comp.top_center_dy + comp.flux_gap_to_squid,
            stem_length = comp.flux_stem_length,
            signal_width = comp.flux_signal_width,
            gap_width = comp.flux_gap_width,
            plate_width = comp.flux_plate_width,
            tail_length = comp.flux_tail_length,
            direction = :down,
            include_launcher = comp.flux_include_launcher,
            launch_trace = comp.flux_launch_trace,
            launch_gap = comp.flux_launch_gap,
            launch_lead_length = comp.flux_launch_lead_length,
            launcher_x_offset = comp.flux_launcher_x_offset,
        )
    end

    if comp.show_dc_line
        # Extra qubit DC line with a DSK-like diagonal 45-degree shift.
        # Geometry:
        #   built-in launcher -> short vertical CPW -> 45-degree diagonal shift -> vertical CPW.
        # This avoids the long horizontal shelf that looked awkward in the previous version.
        dc_style = DeviceLayout.Paths.SimpleCPW(comp.dc_signal_width, comp.dc_gap_width)

        function _dc_launch_advance_y()
            p_tmp = Path(
                Point(0µm, 0µm);
                α0 = -90°,
                name = "qubit_dc_tmp_measure_launch",
                metadata = LayerVocabulary.METAL_NEGATIVE,
            )
            my_launch!(p_tmp, trace1 = comp.dc_signal_width, gap1 = comp.dc_gap_width)
            pt = p1(p_tmp.nodes[end].seg)
            return abs(pt[2])
        end

        dc_launch_len = _dc_launch_advance_y()

        # Put the DC launcher at approximately the same top-row height as the qubit flux launcher.
        dc_y_stem_start = comp.top_center_dy + comp.flux_gap_to_squid +
                          comp.flux_stem_length + comp.dc_launcher_y_gap_correction
        dc_x_launch = comp.top_center_dx + comp.dc_launcher_x_offset
        dc_x_target = comp.top_center_dx + comp.dc_target_x_offset
        dc_y_target = comp.top_center_dy + comp.dc_target_y_offset

        p_dc = Path(
            Point(dc_x_launch, comp.layout_box_center_y + comp.substrate_y/2 + 50µm);
            α0 = -90°,
            name = "qubit_dc_line_builtin_launcher_diagonal45",
            metadata = LayerVocabulary.METAL_NEGATIVE,
        )

        my_launch!(p_dc, trace1 = comp.dc_signal_width, gap1 = comp.dc_gap_width)

        # First drop straight down from the launcher for a long distance,
        # then shift left using a 45-degree diagonal section.
        # Increasing dc_first_vertical moves the diagonal start lower,
        # matching the hand-drawn DSK-like route.
        straight!(p_dc, comp.dc_first_vertical, dc_style)

        dx = dc_x_launch - dc_x_target
        if dx <= 0µm
            error("qubit DC target should be left of the DC launcher. Increase dc_launcher_x_offset or reduce dc_target_x_offset.")
        end

        diag_R = min(dx / 4, comp.dc_jog_radius)
        # A 45-degree line has x-shift = length/sqrt(2).  The bend arcs also
        # contribute a small x-shift, so make the diagonal segment slightly shorter.
        diag_x = max(dx - 2 * diag_R * (1 - cos(π/4)), 0µm)
        diag_L = sqrt(2) * diag_x

        # DC only: use the previous single-bend diagonal style.
        # Keep the flux-line launchers smooth, but do NOT add a second bend
        # or a final vertical segment to the DC line.
        _dl_turn!(p_dc, diag_R, -π/4, dc_style)
        straight!(p_dc, diag_L, dc_style)

        # Add only a small capacitive open gap at the terminal end of the DC line.
        # This keeps the DC routing unchanged while preventing a closed/shorted end.
        straight!(p_dc, comp.dc_end_gap, DeviceLayout.Paths.Trace(comp.dc_signal_width + 2 * comp.dc_gap_width))

        _dl_add_air_bridges!(p_dc, comp.dc_signal_width, comp.dc_gap_width; leading_margin = 350µm, trailing_margin = 25µm, spacing = 40µm)
        _dl_render_path!(cs, p_dc)
    end

    return cs
end

function SchematicDrivenLayout._geometry!(cs::CoordinateSystem, comp::RightPIWithBlueBarAdjacentSymmetricLambda2Meander)
    w_claw = comp.w_claw
    l_claw = comp.l_claw
    claw_gap = comp.claw_gap
    bw = comp.bridge_width
    pi_width = comp.pi_width

    # ------------------------------------------------------------
    # Π capacitor geometry
    # ------------------------------------------------------------
    pi_center_x = comp.pi_dx
    pi_center_y = comp.pi_dy
    pi_left = pi_center_x - pi_width/2
    pi_right = pi_center_x + pi_width/2
    pi_bar_bottom = pi_center_y - w_claw
    pi_bar_center_y = pi_center_y - w_claw/2
    pi_leg_bottom = pi_bar_bottom - l_claw

    top_bar = Rectangle(pi_width, w_claw) + Point(pi_left, pi_bar_bottom)
    left_leg = Rectangle(w_claw, l_claw) + Point(pi_left, pi_leg_bottom)
    right_leg = Rectangle(w_claw, l_claw) + Point(pi_right - w_claw, pi_leg_bottom)
    pi_metal = union2d([top_bar, left_leg, right_leg])

    top_hole = Rectangle(pi_width + 2*claw_gap, w_claw + 2*claw_gap) +
               Point(pi_left - claw_gap, pi_bar_bottom - claw_gap)

    left_hole = Rectangle(w_claw + 2*claw_gap, l_claw + claw_gap) +
                Point(pi_left - claw_gap, pi_leg_bottom - claw_gap)

    right_hole = Rectangle(w_claw + 2*claw_gap, l_claw + claw_gap) +
                 Point(pi_right - w_claw - claw_gap, pi_leg_bottom - claw_gap)

    # ------------------------------------------------------------
    # Existing ㄱ-shaped bridge from qubit/claw hook to Π top bar
    # ------------------------------------------------------------
    if comp.pi_dx <= 0µm
        error("RightPIWithBlueBarAdjacentSymmetricLambda2Meander expects pi_dx > 0 for right-side placement")
    end

    y_min = min(0µm, comp.pi_dy)
    y_max = max(0µm, comp.pi_dy)

    hbar = Rectangle(comp.pi_dx, bw) + Point(0µm, -bw/2)
    vbar = Rectangle(bw, y_max - y_min + comp.bridge_overlap_pi) +
           Point(comp.pi_dx - bw/2, y_min - comp.bridge_overlap_pi/2)
    bridge_geom = union2d([hbar, vbar])

    # Only include the bridge as real metal if requested.
    if comp.render_real_bridge
        pi_cutout = difference2d([top_hole, left_hole, right_hole], [pi_metal, bridge_geom])
    else
        pi_cutout = difference2d([top_hole, left_hole, right_hole], [pi_metal])
    end
    render!(cs, pi_cutout, LayerVocabulary.METAL_NEGATIVE)

    if comp.render_real_bridge
        render!(cs, bridge_geom, LayerVocabulary.METAL_POSITIVE)
    end
    if comp.show_bridge_debug_layer
        render!(cs, bridge_geom, GDSMeta(220, 0))
    end

    # ------------------------------------------------------------
    # Curved λ/2 meander from a DeviceLayout Path, not rectangles.
    # IMPORTANT CHANGE:
    #   The λ/2 CPW is now aligned to the cross/claw hook centerline y = 0,
    #   not to the lower Π capacitor.  This makes the resonator run along the
    #   cross/claw direction, as in your sketch.
    # ------------------------------------------------------------
    path_style = Paths.SimpleCPW(comp.cpw_width, comp.cpw_gap)

    cross_center_y = 0µm
    # Blue buffer/debug layer: claw/cross hook -> meander start.
    # This is intentionally drawn only on GDS 220/0 and NOT underneath the real
    # CPW path, so it appears as a separate flat blue bar adjacent to the meander.
    meander_start_x = comp.blue_bar_length

    # ------------------------------------------------------------
    # Box capacitor between cross/claw and meander
    # ------------------------------------------------------------
    # This is drawn as a real rectangular metal island plus a surrounding
    # METAL_NEGATIVE clearance.  The outer clearance is 24 µm larger on
    # all sides, so it appears as a visible rectangular box/gap in KLayout.
    boxcap_outer_length = comp.boxcap_metal_length + 2 * comp.boxcap_gap
    boxcap_outer_width = comp.boxcap_metal_width + 2 * comp.boxcap_gap
    boxcap_outer_right = meander_start_x
    boxcap_outer_left = boxcap_outer_right - boxcap_outer_length
    boxcap_outer_bottom = cross_center_y - boxcap_outer_width / 2
    boxcap_metal_left = boxcap_outer_left + comp.boxcap_gap
    boxcap_metal_bottom = cross_center_y - comp.boxcap_metal_width / 2

    boxcap_outer = Rectangle(boxcap_outer_length, boxcap_outer_width) +
                   Point(boxcap_outer_left, boxcap_outer_bottom)
    boxcap_metal = Rectangle(comp.boxcap_metal_length, comp.boxcap_metal_width) +
                   Point(boxcap_metal_left, boxcap_metal_bottom)

    # Keep the 160 µm × 24 µm metal island EMPTY/white.
    # To match your second screenshot, also open the right-side wall of the
    # surrounding gap only along the center conductor.  This lets the box-cap
    # island connect smoothly to the λ/2 CPW center trace instead of being
    # blocked by a vertical gap line at the right edge.
    boxcap_right_connector = Rectangle(comp.boxcap_gap + 2µm, comp.boxcap_metal_width) +
                             Point(boxcap_metal_left + comp.boxcap_metal_length - 1µm,
                                   boxcap_metal_bottom)
    if comp.boxcap_open_to_meander
        boxcap_gap_region = difference2d([boxcap_outer], [boxcap_metal, boxcap_right_connector])
    else
        boxcap_gap_region = difference2d([boxcap_outer], [boxcap_metal])
    end

    if comp.show_meander_connection_buffer
        # Draw blue/debug connection only up to the box capacitor clearance,
        # so the box is not covered by the blue bar.
        # For the 160 µm × 24 µm boxcap with 24 µm gap, boxcap_outer_left = 608 - 208 = 400 µm.
        # Therefore the blue/debug bar runs exactly 400 µm from the claw hook to the boxcap.
        buffer_stop_x = comp.show_box_capacitor ? boxcap_outer_left : meander_start_x
        if buffer_stop_x > 0µm
            claw_to_box_buffer = Rectangle(buffer_stop_x, comp.buffer_width) +
                                 Point(0µm, cross_center_y - comp.buffer_width/2)
            render!(cs, union2d([bridge_geom, claw_to_box_buffer]), comp.buffer_layer)
        else
            render!(cs, bridge_geom, comp.buffer_layer)
        end
    end

    if comp.show_box_capacitor
        # IMPORTANT: do NOT render boxcap_metal on METAL_POSITIVE.
        # Your GDS view uses the METAL_NEGATIVE clearance layer; therefore
        # the actual 160 µm × 24 µm capacitor metal island must remain empty/white,
        # surrounded by a 24 µm drawn gap/clearance.
        #
        # Detailed connection requested in the second screenshot:
        # extend the upper/lower CPW gaps slightly LEFT into the 160 µm × 24 µm
        # box island. This creates the two small gap notches at the right end
        # of the box, while the CPW center conductor remains continuous.
        notch_len = comp.boxcap_cpw_gap_notch_length
        upper_cpw_gap_notch = Rectangle(notch_len, comp.boxcap_gap + comp.boxcap_metal_width/2 -  comp.cpw_width/2) +
                              Point(boxcap_outer_right - notch_len,
                                    cross_center_y + comp.cpw_width/2)
        lower_cpw_gap_notch = Rectangle(notch_len, -comp.cpw_width -comp.cpw_width) +
                              Point(boxcap_outer_right - notch_len,
                                    cross_center_y - comp.cpw_width/2)

        boxcap_with_cpw_detail = union2d([boxcap_gap_region,
                                          upper_cpw_gap_notch,
                                          lower_cpw_gap_notch])
        render!(cs, boxcap_with_cpw_detail, LayerVocabulary.METAL_NEGATIVE)
    end

    if comp.show_lambda2_meander
        # Move the real CPW path start to the RIGHT END of the blue bar.
        # Therefore the CPW meander no longer overlaps the blue bar.
        p_lambda = Path(
            Point(meander_start_x, cross_center_y);
            α0 = 0.0,
            name = "lambda2_5ghz_adjacent_to_blue_bar_symmetric_meander",
            metadata = LayerVocabulary.METAL_NEGATIVE,
        )

        # Short flat CPW transition after the blue bar, then the curved meander.
        straight!(p_lambda, comp.meander_input_stub, path_style)

        # Centered/symmetric meander around the cross/claw centerline y = 0.
        n = comp.n_meander_turns                 # number of 180-degree U-turns; use odd n for left/right symmetric end lanes
        R = comp.bend_radius
        arc_length = (n + 1) * π * R             # n U-turns + two quarter-turns
        H = (comp.lambda2_total_length - comp.meander_input_stub - comp.output_flat_length - arc_length) / n + 2R
        if H <= 4R
            error("Increase lambda2_total_length or reduce bend_radius/n_meander_turns: centered meander height is too small")
        end
        v_full = H - 2R
        v_half = H/2 - 2R
        if v_half <= 0µm
            error("Centered meander requires H/2 > 2*bend_radius. Increase total length or reduce bend radius.")
        end

        # Enter upward from the centerline, make alternating top/bottom U-turns,
        # then return exactly to the same centerline before the output extension.
        # With an ODD n_meander_turns, the first and last partial vertical lanes
        # are mirror images, so the meander looks symmetric left-to-right.
        _dl_turn!(p_lambda, R, π/2, path_style)      # east -> north
        straight!(p_lambda, v_half, path_style)

        heading_is_north = true
        for k in 1:n
            if heading_is_north
                _dl_turn!(p_lambda, R, -π, path_style)  # top U-turn: north -> south
                heading_is_north = false
            else
                _dl_turn!(p_lambda, R, π, path_style)   # bottom U-turn: south -> north
                heading_is_north = true
            end

            if k == n
                straight!(p_lambda, v_half, path_style)
            else
                straight!(p_lambda, v_full, path_style)
            end
        end

        # Exit horizontally to the right from the same centerline.
        if heading_is_north
            _dl_turn!(p_lambda, R, -π/2, path_style)    # north -> east
        else
            _dl_turn!(p_lambda, R, π/2, path_style)     # south -> east
        end
        straight!(p_lambda, comp.output_flat_length, path_style)

        # Use a larger spacing on the λ/2 meander path so each curved turn carries only ~3 bridges.
        _dl_add_feedline_meander_air_bridges!(p_lambda, comp.cpw_width, comp.cpw_gap; leading_margin = 40µm, trailing_margin = 40µm, spacing = 40µm)
        _dl_render_path!(cs, p_lambda)
    end

    # TC: flux line comes from below and ends in a horizontal T-cap
    # below the TC SQUID, matching the user's rotated TC sketch.
    if comp.show_tc_fluxline
        tc_gap_center_y = pi_bar_bottom - comp.claw_gap/2 + 12µm
        _draw_fluxline_Tcap!(cs;
            name = "tc_fluxline_Tcap",
            x = pi_center_x + comp.tc_flux_x_offset,
            y_end = tc_gap_center_y - comp.tc_flux_gap_to_squid,
            stem_length = comp.tc_flux_stem_length,
            signal_width = comp.tc_flux_signal_width,
            gap_width = comp.tc_flux_gap_width,
            plate_width = comp.tc_flux_plate_width,
            tail_length = comp.tc_flux_tail_length,
            direction = :up,
            include_launcher = comp.tc_flux_include_launcher,
            launch_trace = comp.tc_flux_launch_trace,
            launch_gap = comp.tc_flux_launch_gap,
            launch_lead_length = comp.tc_flux_launch_lead_length,
            launcher_x_offset = comp.tc_flux_launcher_x_offset,
        )
    end

    return cs
end


# -------------------------------------------------------------------------
# Local component: same ClawedMeanderingReadout hook/claw placement,
# with an added manually drawn λ/4 resonator that goes left, bends down,
# then meanders horizontally as in the sketch.
#
# This is defined inside this layout file only.  It does not modify
# components/ReadoutResonators/clawed_meandering_readout.jl.
# -------------------------------------------------------------------------
@compdef struct ClawedReadoutLambda4Down <: Component
    name            = "rres_lambda4_down"
    signal_width    = 10.0μm
    gap_width       = 6.0μm
    total_length    = 3500μm       # 7.5 GHz λ/4 starting point for eps_eff ≈ 6.35
    coupling_length = 180μm
    coupling_gap    = 10μm
    coupling_end_gap = 0µm
    bend_radius     = 64μm
    n_meander_turns = 1            # keep original hook/claw placement
    arm_length      = 0µm
    hanger_length   = 0µm
    w_shield        = 6μm
    w_claw          = 24μm
    l_claw          = 80μm
    claw_gap        = 8μm
    w_grasp         = 72μm
    bridge_straight_leading_margin = 10μm
    bridge_straight_trailing_margin = 10μm
    bridge_straight_spacing = 40μm
    bridge_turn_leading_margin = 15μm
    bridge_turn_trailing_margin = 15μm
    bridge_turn_spacing = 40μm
    include_bridges = false

    # Shape knobs for the manually drawn λ/4 resonator.
    # The resonator exits from the bottom of the claw, goes DOWN first,
    # then forms a horizontal serpentine below the qubit.
    vertical_drop   = 620μm        # drop below qubit/PI before meander starts
    horizontal_runs = 6            # gives run_length ≈ 372 µm for 7.5 GHz λ/4

    # Feedline coupled to the λ/4 resonator.
    # Use the same CPW dimensions as DSK.jl: signal_width=10 µm, gap_width=6 µm.
    # feedline_gap is the ground-strip distance between the two CPW gap regions.
    include_feedline = false
    feedline_gap = 5µm
    feedline_overhang = 160µm
end

function SchematicDrivenLayout.hooks(rres::ClawedReadoutLambda4Down)
    # Exactly the same hook formula as ClawedMeanderingReadout, so the
    # qubit/claw placement does not move.
    qubit_hook = PointHook(
        Point(
            zero(rres.w_claw),
            -(
                rres.arm_length +
                rres.hanger_length +
                (3 + 2 * rres.n_meander_turns) * rres.bend_radius +
                rres.coupling_gap +
                rres.gap_width +
                rres.signal_width / 2 +
                rres.w_shield +
                2 * rres.claw_gap +
                rres.w_claw
            )
        ),
        90°
    )
    feedline_hook = PointHook(zero(Point{typeof(rres.w_claw)}), -90°)
    return (qubit = qubit_hook, feedline = feedline_hook)
end

function SchematicDrivenLayout._geometry!(
    cs::CoordinateSystem,
    rres::ClawedReadoutLambda4Down
)
    (;
        signal_width,
        gap_width,
        total_length,
        coupling_length,
        coupling_gap,
        coupling_end_gap,
        bend_radius,
        n_meander_turns,
        arm_length,
        hanger_length,
        w_shield,
        w_claw,
        l_claw,
        claw_gap,
        w_grasp,
        vertical_drop,
        horizontal_runs,
        include_feedline,
        feedline_gap,
        feedline_overhang,
    ) = rres

    if n_meander_turns <= 0
        error("Keep n_meander_turns > 0 to preserve the original ClawedMeanderingReadout hook/claw position.")
    end

    style = DeviceLayout.Paths.SimpleCPW(signal_width, gap_width)
    cap_style = DeviceLayout.Paths.SimpleTrace(signal_width + 2 * gap_width)

    # Same start point as ClawedMeanderingReadout.
    p0 = Point(-coupling_length / 2, -coupling_gap - style.gap - style.trace / 2)

    # ------------------------------------------------------------------
    # 1) Build the original full ClawedMeanderingReadout path internally.
    #    It is not rendered.  Its endpoint pt0 is used to draw the claw
    #    in exactly the same place and shape as the original component.
    # ------------------------------------------------------------------
    pres = Path(p0, α0 = 0°)
    n_bends = 3 + 2 * n_meander_turns
    straight_length =
        (
            total_length - 3 * coupling_length / 2 - n_bends * pi * bend_radius / 2 -
            arm_length - hanger_length
        ) / n_meander_turns

    straight!(pres, coupling_end_gap, cap_style)
    straight!(pres, coupling_length - coupling_end_gap, style)
    turn!(pres, -90°, bend_radius)
    straight!(pres, hanger_length)
    turn!(pres, -90°, bend_radius)
    straight!(pres, straight_length / 2 + coupling_length / 2)
    turn!(pres, 180°, bend_radius)

    meander_length =
        (n_meander_turns - 1) * (straight_length + pi * bend_radius) + straight_length / 2 -
        bend_radius
    meander!(pres, meander_length, straight_length, bend_radius, -180°)
    turn!(pres, (-1)^n_meander_turns * 90°, bend_radius)
    straight!(pres, arm_length)

    arm_trace = style.trace
    pt0 = p1(pres.nodes[end].seg)

    # ------------------------------------------------------------------
    # 2) Draw the claw exactly as in ClawedMeanderingReadout.
    # ------------------------------------------------------------------
    claw_hole1 = Rectangle(arm_trace, claw_gap) + pt0 + Point(-arm_trace / 2, -claw_gap)

    claw_hole2 =
        Rectangle(w_grasp + 2 * w_shield + 4 * claw_gap + 2 * w_claw, w_claw + 2 * claw_gap)
    claw_hole2 = flushtop(claw_hole2, claw_hole1, centered = true)

    claw_hole3 = Rectangle(w_claw + 2 * claw_gap, l_claw)
    claw_hole3 = flushleft(below(claw_hole3, claw_hole2), claw_hole2)

    claw_hole4 = flushright(claw_hole3, claw_hole2)

    claw1 = Rectangle(arm_trace, claw_gap)
    claw1 = flushtop(claw1, claw_hole1, centered = true)

    claw2 = Rectangle(w_grasp + 2 * w_shield + 2 * claw_gap + 2 * w_claw, w_claw)
    claw2 = below(claw2, claw1, centered = true)

    claw3 = Rectangle(w_claw, l_claw)
    claw3 = flushleft(below(claw3, claw2), claw2)

    claw4 = flushright(claw3, claw2)

    claw = difference2d(
        [claw_hole1, claw_hole2, claw_hole3, claw_hole4],
        [claw1, claw2, claw3, claw4]
    )
    render!(cs, MeshSized(2 * claw_gap)(claw), LayerVocabulary.METAL_NEGATIVE)

    # ------------------------------------------------------------------
    # 3) Draw the new λ/4 resonator in the requested global DOWN-facing shape.
    #
    # Important:
    #   This component is rotated by the schematic fuse() operation through
    #   the :qubit hook.  In the rendered/global layout:
    #       local -x  -> global down
    #       local -y  -> global right
    #
    # Therefore the resonator must be drawn first toward local -x, not local -y.
    # That is why the previous attempts kept turning sideways/upward.
    # ------------------------------------------------------------------
    n_runs = horizontal_runs
    if n_runs < 2
        error("horizontal_runs must be at least 2.")
    end

    # Start just outside the readout claw/coupler.
    claw_outer_width = w_grasp + 2*w_shield + 4*claw_gap + 2*w_claw
    stem_x = pt0[1] - claw_outer_width/2 - 45µm
    stem_y = pt0[2] - claw_gap/2

    # Length accounting:
    #   vertical_drop along local -x, which renders as global down
    #   first 90-degree bend
    #   n_runs horizontal straights along local ±y, which render as global left/right
    #   n_runs-1 U-turns
    turn_length = (pi/2) * bend_radius + (n_runs - 1) * pi * bend_radius
    run_length = (total_length - vertical_drop - turn_length) / n_runs
    if run_length <= 2*bend_radius
        error("λ/4 run_length is too short. Reduce vertical_drop/horizontal_runs/bend_radius or increase total_length.")
    end

    # Start at the claw side, then make one 90-degree turn into the
    # downward stem.  This connects the resonator to the claw instead of
    # leaving the vertical stem disconnected.
    #
    # In this fused orientation:
    #   local +y -> global left/right connection into the claw
    #   local -x -> global down
    # Put the connector on the same level as the claw opening.
    # The previous version used stem_y - bend_radius, which left a one-bend-radius
    # vertical gap between the connector and the claw.
    # Shift the connector upward so it meets the claw opening.
    # The previous value was still below the claw after schematic rotation.
    connector_start = Point(stem_x + l_claw + w_claw + 2*claw_gap + 7µm, stem_y + claw_gap - 4µm)

    pr = Path(
        connector_start;
        α0 = π/2,
        name = "lambda4_7p5_global_down_readout",
        metadata = LayerVocabulary.METAL_NEGATIVE,
    )

    # Short connector into the claw, then one bend to face down.
    # Increase the top horizontal connector by 200 µm (blue-marked part).
    connector_extra = 150µm
    connector_length = bend_radius + connector_extra
    straight!(pr, connector_length, style)
    _dl_turn!(pr, bend_radius, π/2, style)       # local +y -> local -x, renders into global down

    # Add a feedline parallel to the top λ/4 connector.
    #
    # For two identical CPWs, center-to-center separation giving a ground strip
    # feedline_gap between their two gap regions is:
    #   signal_width + 2*gap_width + feedline_gap
    # With 10/6 CPW and feedline_gap=5 µm, this is 27 µm.
    if include_feedline
        feedline_center_sep = signal_width + 2*gap_width + feedline_gap
        p_feed = Path(
            connector_start + Point(feedline_center_sep, -feedline_overhang);
            α0 = π/2,
            name = "readout_feedline_5um_gap",
            metadata = LayerVocabulary.METAL_NEGATIVE,
        )
        straight!(p_feed, connector_length + 2*feedline_overhang, style)
        _dl_add_feedline_meander_air_bridges!(p_feed, signal_width, gap_width; leading_margin = 25µm, trailing_margin = 25µm, spacing = 40µm)
        _dl_render_path!(cs, p_feed)
    end

    # Decrease the vertical stem by 200 µm (red-marked part).
    straight!(pr, vertical_drop - connector_extra, style)

    # Turn into the horizontal serpentine below the device.
    # local west -> local south; local south renders as global right.
    _dl_turn!(pr, bend_radius, π/2, style)

    for k in 1:n_runs
        straight!(pr, run_length, style)

        if k < n_runs
            # Alternate U-turns.  In the final rendered layout this creates
            # the left-right horizontal serpentine below the readout claw.
            if isodd(k)
                _dl_turn!(pr, bend_radius, -π, style)
            else
                _dl_turn!(pr, bend_radius, π, style)
            end
        end
    end

    # Use a larger spacing on the λ/4 serpentine path so each curved turn carries only ~3 bridges.
    _dl_add_feedline_meander_air_bridges!(pr, signal_width, gap_width; leading_margin = 40µm, trailing_margin = 40µm, spacing = 40µm)
    _dl_render_path!(cs, pr)

    # Mesh control around the claw only.
    shield1 = below(Rectangle(w_grasp + 2 * w_shield, w_shield), claw_hole2, centered = true)
    shield2 = flushleft(below(Rectangle(w_shield, l_claw - w_shield), shield1), shield1)
    shield3 = flushright(below(Rectangle(w_shield, l_claw - w_shield), shield1), shield1)
    shield = union2d([shield1, shield2, shield3])
    render!(cs, MeshSized(2 * w_shield)(only_simulated(shield)), LayerVocabulary.MESH_CONTROL)

    return cs
end


function test()
    return test_right()
end

function test_right()
    return test(; side = :right)
end

function test_left()
    return test(; side = :left)
end

function test(; side::Symbol = :right, add_right_pi::Bool = true)
    reset_uniquename!()

    # Wider chip so the right-shifted λ/2 meander is not clipped.
    substrate_x = 5mm
    substrate_y = 5mm

    qubit_signal_width = 24µm
    qubit_signal_gap = 24µm

    pi_claw_gap = 24µm

    qubit = CrossQubit(;
        name = "q_4p8_140um",
        arm_length = 140µm,
        signal_width = qubit_signal_width,
        signal_gap = qubit_signal_gap,
        junction_separation = 13µm,
        hook_extension = 55µm,
    )

    # Qubit asymmetric SQUID.  These use the built-in CrossQubit JJ hooks,
    # following the DSK.jl fuse pattern.
    qubit_jj_large = JosephsonJunction(;
        name = "q_squid_large_jj",
        width = QUBIT_JJ_LARGE_WIDTH,
        length = SQUID_JJ_LENGTH,
        gap = SQUID_JJ_GAP,
    )
    qubit_jj_small = JosephsonJunction(;
        name = "q_squid_small_jj",
        width = QUBIT_JJ_SMALL_WIDTH,
        length = SQUID_JJ_LENGTH,
        gap = SQUID_JJ_GAP,
    )

    # Anchor for the qubit SQUID at the TOP of the CrossQubit.
    q_top_squid_anchor = QubitTopSQUIDHooks(;
        name = "q_top_squid_anchor",
        top_center_dx = qubit_signal_gap + qubit.arm_length + qubit_signal_width/2,
        top_center_dy = qubit_signal_gap + qubit.arm_length + qubit_signal_width/2,
        jj_spacing = 13µm,
        substrate_y = substrate_y,
        layout_box_center_y = 0µm,
    )

    # Tunable-coupler asymmetric SQUID.  These standard JJs are fused to
    # vertical hooks defined on RightPIWithBlueBarAdjacentSymmetricLambda2Meander.
    tc_jj_large = JosephsonJunction(;
        name = "tc_squid_large_jj",
        width = TC_JJ_LARGE_WIDTH,
        length = SQUID_JJ_LENGTH,
        gap = SQUID_JJ_GAP,
    )
    tc_jj_small = JosephsonJunction(;
        name = "tc_squid_small_jj",
        width = TC_JJ_SMALL_WIDTH,
        length = SQUID_JJ_LENGTH,
        gap = SQUID_JJ_GAP,
    )

    # Same readout claw placement as ClawedMeanderingReadout,
    # plus a manually drawn 7.5 GHz λ/4 resonator going left/down.
    readout_resonator = ClawedReadoutLambda4Down(;
        name = "rres_7p5_lambda4_down",
        coupling_length = 180µm,
        coupling_gap = 10µm,
        total_length = 3500µm,
        w_shield = 6µm,
        w_claw = 24µm,
        l_claw = 80µm,
        claw_gap = 8µm,
        w_grasp = qubit_signal_width + 2*qubit_signal_gap,
        n_meander_turns = 1,
        arm_length = 0µm,
        hanger_length = 0µm,
        bend_radius = 64µm,
        bridge_straight_leading_margin = 10µm,
        bridge_straight_trailing_margin = 10µm,
        bridge_straight_spacing = 40µm,
        bridge_turn_leading_margin = 15µm,
        bridge_turn_trailing_margin = 15µm,
        bridge_turn_spacing = 40µm,
        include_bridges = false,
        vertical_drop = 455µm,
        horizontal_runs = 6,
        include_feedline = false,
        feedline_gap = 5µm,
        feedline_overhang = 160µm,
    )


    # Removed bottom claw readout resonator as requested.

    right_left_location = side == :right ? 1 : side == :left ? -1 : error("side must be :right or :left")

    p_anchor = Path(
        Point(0µm, -250µm);
        name = "p_vertical_anchor",
        α0 = π/2,
        metadata = LayerVocabulary.METAL_NEGATIVE,
    )
    straight!(p_anchor, 500µm, Paths.NoRender())

    g = SchematicGraph("test")
    p_anchor_node = add_node!(g, p_anchor)
    qubit_node = add_node!(g, qubit)

    # Add qubit SQUID to the TOP of the cross capacitor.
    # Do not use the built-in :jj_cw/:jj_ccw side hooks here; those put the
    # SQUID at the side of the cross.  The anchor below relocates the SQUID
    # to the top and gives the two JJs horizontal orientation.
    q_top_squid_node = fuse!(g, qubit_node => :claw, q_top_squid_anchor => :qubit_claw)
    fuse!(g, q_top_squid_node => :q_jj_large, qubit_jj_large => :qubit)
    fuse!(g, q_top_squid_node => :q_jj_small, qubit_jj_small => :qubit)

    # Existing resonator claw connection.
    resonator_node = fuse!(g, qubit_node => :claw, readout_resonator => :qubit)

    attach!(
        g,
        p_anchor_node,
        resonator_node => :feedline,
        0µm;
        i = 1,
        location = right_left_location,
    )

    if add_right_pi
        pi_component = RightPIWithBlueBarAdjacentSymmetricLambda2Meander(;
            name = "right_pi_with_blue_bar_adjacent_symmetric_lambda2_meander",
            w_shield = 6µm,
            w_claw = 24µm,
            l_claw = 120µm,
            claw_gap = pi_claw_gap,
            w_grasp = qubit_signal_width + 2*qubit_signal_gap,

            # Π location relative to the fused cross/claw hook.
            pi_dx = 2*qubit.arm_length + qubit_signal_width + 2*qubit_signal_gap + pi_claw_gap + 64µm,
            pi_dy = -qubit_signal_width/2 - qubit_signal_gap - pi_claw_gap - 4µm,

            bridge_width = 12µm,
            bridge_overlap_pi = 8µm,
            show_bridge_debug_layer = false,
            render_real_bridge = false,
            hook_direction = π,

            # λ/2, 5 GHz starting design: 400 µm blue buffer from claw to boxcap; meander starts at box right edge.
            lambda2_total_length = 11360µm,
            cpw_width = 10µm,
            cpw_gap = 6µm,
            blue_bar_length = 664µm,
            meander_input_stub = 180µm,
            output_flat_length = 180µm,
            bend_radius = 80µm,
            n_meander_turns = 9,
            meander_overlap_pi = 20µm,
            show_meander_connection_buffer = true,
            buffer_layer = GDSMeta(220, 0),
            buffer_width = 12µm,

            # Box capacitor requested: metal 160 µm × 24 µm, gap 24 µm.
            show_box_capacitor = true,
            boxcap_metal_length = 246µm,
            boxcap_metal_width = 10µm,
            boxcap_gap = 24µm,
            boxcap_touch_meander_gap = true,
            boxcap_open_to_meander = true,
            boxcap_cpw_gap_notch_length = 24µm,
        )

        # The full Π + flat-lead curved λ/2 meander is inside this component.
        pi_node = fuse!(g, qubit_node => :claw, pi_component => :blue_bridge)

        # Add vertical tunable-coupler SQUID to the PI capacitor.
        fuse!(g, pi_node => :tc_jj_large, tc_jj_large => :qubit)
        fuse!(g, pi_node => :tc_jj_small, tc_jj_small => :qubit)

        # Bottom claw readout resonator removed; keep all other geometry unchanged.
    end

    floorplan = plan(g)
    check!(floorplan)

    chip = centered(Rectangle(substrate_x, substrate_y))
    sim_area = centered(Rectangle(substrate_x, substrate_y))

    render!(floorplan.coordinate_system, sim_area, LayerVocabulary.SIMULATED_AREA)
    render!(floorplan.coordinate_system, sim_area, LayerVocabulary.WRITEABLE_AREA)
    render!(floorplan.coordinate_system, chip, GDSMeta(703, 0))

    c = Cell("test", nm)
    render!(c, floorplan, L1_TARGET, strict = :no, simulation = true)
    flatten!(c)

    outdir = joinpath(@__DIR__, "..", "..", "outputs")
    mkpath(outdir)
    suffix = side == :right ? "right_claw" : "left_claw"
    save(joinpath(outdir, "260605_Qubit_Final2.gds"), c)

    return c
end



# -------------------------------------------------------------------------
# Override for a true two-sided device sharing ONE central 5 GHz λ/2 bus.
#
# Left half:  qubit/readout + PI + central 5 GHz λ/2 bus.
# Right half: mirrored qubit/readout + PI only; the bus is suppressed so the
#             final device has one shared central bus, not two overlapping buses.
# -------------------------------------------------------------------------
function _build_half_cell(; side::Symbol = :right, add_right_pi::Bool = true,
                          show_lambda2_meander::Bool = true,
                          cellname::String = "half",
                          render_layout_boxes::Bool = true,
                          layout_box_center_x = 0µm,
                          layout_box_center_y = 868µm)
    reset_uniquename!()

    substrate_x = 5mm
    substrate_y = 5mm

    qubit_signal_width = 24µm
    qubit_signal_gap = 24µm

    pi_claw_gap = 24µm

    qubit = CrossQubit(;
        name = "q_4p8_140um",
        arm_length = 140µm,
        signal_width = qubit_signal_width,
        signal_gap = qubit_signal_gap,
        junction_separation = 13µm,
        hook_extension = 55µm,
    )

    # Qubit asymmetric SQUID.  These use the built-in CrossQubit JJ hooks,
    # following the DSK.jl fuse pattern.
    qubit_jj_large = JosephsonJunction(;
        name = "q_squid_large_jj",
        width = QUBIT_JJ_LARGE_WIDTH,
        length = SQUID_JJ_LENGTH,
        gap = SQUID_JJ_GAP,
    )
    qubit_jj_small = JosephsonJunction(;
        name = "q_squid_small_jj",
        width = QUBIT_JJ_SMALL_WIDTH,
        length = SQUID_JJ_LENGTH,
        gap = SQUID_JJ_GAP,
    )

    # Anchor for the qubit SQUID at the TOP of the CrossQubit.
    q_top_squid_anchor = QubitTopSQUIDHooks(;
        name = "q_top_squid_anchor",
        top_center_dx = qubit_signal_gap + qubit.arm_length + qubit_signal_width/2,
        top_center_dy = qubit_signal_gap + qubit.arm_length + qubit_signal_width/2,
        jj_spacing = 13µm,
        substrate_y = substrate_y,
        layout_box_center_y = layout_box_center_y,
    )

    # Tunable-coupler asymmetric SQUID.  These standard JJs are fused to
    # vertical hooks defined on RightPIWithBlueBarAdjacentSymmetricLambda2Meander.
    tc_jj_large = JosephsonJunction(;
        name = "tc_squid_large_jj",
        width = TC_JJ_LARGE_WIDTH,
        length = SQUID_JJ_LENGTH,
        gap = SQUID_JJ_GAP,
    )
    tc_jj_small = JosephsonJunction(;
        name = "tc_squid_small_jj",
        width = TC_JJ_SMALL_WIDTH,
        length = SQUID_JJ_LENGTH,
        gap = SQUID_JJ_GAP,
    )

    readout_resonator = ClawedReadoutLambda4Down(;
        name = "rres_7p5_lambda4_down",
        coupling_length = 180µm,
        coupling_gap = 10µm,
        total_length = 3500µm,
        w_shield = 6µm,
        w_claw = 24µm,
        l_claw = 80µm,
        claw_gap = 8µm,
        w_grasp = qubit_signal_width + 2*qubit_signal_gap,
        n_meander_turns = 1,
        arm_length = 0µm,
        hanger_length = 0µm,
        bend_radius = 64µm,
        bridge_straight_leading_margin = 10µm,
        bridge_straight_trailing_margin = 10µm,
        bridge_straight_spacing = 40µm,
        bridge_turn_leading_margin = 15µm,
        bridge_turn_trailing_margin = 15µm,
        bridge_turn_spacing = 40µm,
        include_bridges = false,
        vertical_drop = 455µm,
        horizontal_runs = 6,
        include_feedline = false,
        feedline_gap = 5µm,
        feedline_overhang = 160µm,
    )

    right_left_location = side == :right ? 1 : side == :left ? -1 : error("side must be :right or :left")

    p_anchor = Path(
        Point(0µm, -250µm);
        name = "p_vertical_anchor",
        α0 = π/2,
        metadata = LayerVocabulary.METAL_NEGATIVE,
    )
    straight!(p_anchor, 500µm, Paths.NoRender())

    g = SchematicGraph(cellname)
    p_anchor_node = add_node!(g, p_anchor)
    qubit_node = add_node!(g, qubit)

    # Add qubit SQUID to the TOP of the cross capacitor.
    # Do not use the built-in :jj_cw/:jj_ccw side hooks here; those put the
    # SQUID at the side of the cross.  The anchor below relocates the SQUID
    # to the top and gives the two JJs horizontal orientation.
    q_top_squid_node = fuse!(g, qubit_node => :claw, q_top_squid_anchor => :qubit_claw)
    fuse!(g, q_top_squid_node => :q_jj_large, qubit_jj_large => :qubit)
    fuse!(g, q_top_squid_node => :q_jj_small, qubit_jj_small => :qubit)

    resonator_node = fuse!(g, qubit_node => :claw, readout_resonator => :qubit)

    attach!(
        g,
        p_anchor_node,
        resonator_node => :feedline,
        0µm;
        i = 1,
        location = right_left_location,
    )

    if add_right_pi
        pi_component = RightPIWithBlueBarAdjacentSymmetricLambda2Meander(;
            name = "right_pi_with_blue_bar_adjacent_symmetric_lambda2_meander",
            w_shield = 6µm,
            w_claw = 24µm,
            l_claw = 120µm,
            claw_gap = pi_claw_gap,
            w_grasp = qubit_signal_width + 2*qubit_signal_gap,

            pi_dx = 2*qubit.arm_length + qubit_signal_width + 2*qubit_signal_gap + pi_claw_gap + 64µm,
            pi_dy = -qubit_signal_width/2 - qubit_signal_gap - pi_claw_gap - 4µm,

            bridge_width = 12µm,
            bridge_overlap_pi = 8µm,
            show_bridge_debug_layer = false,
            render_real_bridge = false,
            hook_direction = π,

            lambda2_total_length = 11360µm,
            cpw_width = 10µm,
            cpw_gap = 6µm,
            blue_bar_length = 664µm,
            meander_input_stub = 180µm,
            output_flat_length = 180µm,
            bend_radius = 80µm,
            n_meander_turns = 9,
            meander_overlap_pi = 20µm,
            show_meander_connection_buffer = true,
            buffer_layer = GDSMeta(220, 0),
            buffer_width = 12µm,

            show_box_capacitor = true,
            boxcap_metal_length = 246µm,
            boxcap_metal_width = 10µm,
            boxcap_gap = 24µm,
            boxcap_touch_meander_gap = true,
            boxcap_open_to_meander = true,
            boxcap_cpw_gap_notch_length = 24µm,

            # KEY: suppress the duplicated bus only on the mirrored right half.
            show_lambda2_meander = show_lambda2_meander,
        )

        pi_node = fuse!(g, qubit_node => :claw, pi_component => :blue_bridge)

        # Add vertical tunable-coupler SQUID to the PI capacitor.
        fuse!(g, pi_node => :tc_jj_large, tc_jj_large => :qubit)
        fuse!(g, pi_node => :tc_jj_small, tc_jj_small => :qubit)
    end

    floorplan = plan(g)
    check!(floorplan)

    # Draw the 5 mm × 5 mm layout boxes only when requested.
    # In the final two-sided device, these boxes should appear only once
    # on layers 100/0, 101/0, and 703/0, centered at x = 2029 µm.
    if render_layout_boxes
        layout_box_offset = Point(layout_box_center_x, layout_box_center_y)
        chip = centered(Rectangle(substrate_x, substrate_y)) + layout_box_offset
        sim_area = centered(Rectangle(substrate_x, substrate_y)) + layout_box_offset

        render!(floorplan.coordinate_system, sim_area, LayerVocabulary.SIMULATED_AREA)
        render!(floorplan.coordinate_system, sim_area, LayerVocabulary.WRITEABLE_AREA)
        render!(floorplan.coordinate_system, chip, GDSMeta(703, 0))
    end

    # ------------------------------------------------------------------
    # Global readout feedline, DSK-style.
    # One chip-wide CPW feedline runs underneath the two λ/4 resonators.
    # This replaces the short local feedline pieces near each resonator.
    #
    # CPW dimensions follow DSK.jl:
    #   cpw_width = 10 µm
    #   cpw_gap   = 6 µm
    #
    # The y-position is chosen so that the feedline sits just below the
    # λ/4 meander open ends.  Adjust feedline_y if you want the external
    # coupling gap to the λ/4 resonators to be larger/smaller.
    # ------------------------------------------------------------------
    if cellname == "left_half_with_single_bus"
        feedline_trace = 10µm
        feedline_gap_width = 6µm
        feedline_style = Paths.SimpleCPW(feedline_trace, feedline_gap_width)

        # Approximate global feedline height for the 5 mm chip.
        # Move this upward/downward to tune the coupling gap to the λ/4 open ends.
        feedline_y = -1352µm

        # Left launch and horizontal feedline.
        p_feedline = Path(
            Point(2029µm - substrate_x/2 + 200µm, feedline_y);
            name = "global_readout_feedline",
            α0 = 0,
            metadata = LayerVocabulary.METAL_NEGATIVE,
        )
        my_launch!(p_feedline, trace1 = feedline_trace, gap1 = feedline_gap_width)

        # Main line across the chip.
        straight!(p_feedline, substrate_x - 1100µm, feedline_style)

        # Right launch drawn from the right edge back into the same line.
        # This gives the two-ended launch/feedline appearance like the sketch.
        p_feedline_r = Path(
            Point(2029µm + substrate_x/2 - 200µm, feedline_y);
            name = "global_readout_feedline_right_launch",
            α0 = π,
            metadata = LayerVocabulary.METAL_NEGATIVE,
        )
        my_launch!(p_feedline_r, trace1 = feedline_trace, gap1 = feedline_gap_width)
        straight!(p_feedline_r, 250µm, feedline_style)

        _dl_add_feedline_meander_air_bridges!(p_feedline, feedline_trace, feedline_gap_width; leading_margin = 900µm, trailing_margin = 900µm, spacing = 40µm)
        # No air bridges on the short right-launch feedline segment; avoids bridges inside/near the launcher.
        # _dl_add_feedline_meander_air_bridges!(p_feedline_r, feedline_trace, feedline_gap_width; leading_margin = 350µm, trailing_margin = 25µm, spacing = 40µm)

        render!(floorplan.coordinate_system, p_feedline, LayerVocabulary.METAL_NEGATIVE)
        render!(floorplan.coordinate_system, p_feedline_r, LayerVocabulary.METAL_NEGATIVE)
    end

    c = Cell(cellname, nm)
    render!(c, floorplan, L1_TARGET, strict = :no, simulation = true)
    flatten!(c)

    return c
end


# -------------------------------------------------------------------------
# Layer 800 marker boxes.
# Coordinates are in the final top-cell coordinate system.  Each listed box
# is drawn together with its left/right mirror about x = 4062 µm / 2.
# -------------------------------------------------------------------------
const LAYER800_MARKER = GDSMeta(800, 0)

function _render_layer800_marker_boxes!(c::Cell; x_mirror_offset = 4062µm)
    boxes = [
        # (left x, right x, lower y, upper y)
        # Note: box 2 uses 887.3 µm as the right edge so it is a 4 µm-wide box,
        # matching the style of the other requested marker boxes.
        (552.7µm, 556.7µm, -65µm, -61µm),
        (833.3µm, 837.3µm, -375µm, -371µm),
        (123µm,   127µm,   -1334µm, -1312µm),
    ]

    for (x1, x2, y1, y2) in boxes
        xmin = min(x1, x2)
        xmax = max(x1, x2)
        ymin = min(y1, y2)
        ymax = max(y1, y2)

        box = Rectangle(xmax - xmin, ymax - ymin) + Point(xmin, ymin)
        render!(c, box, LAYER800_MARKER)

        mxmin = x_mirror_offset - xmax
        mxmax = x_mirror_offset - xmin
        mirror_box = Rectangle(mxmax - mxmin, ymax - ymin) + Point(mxmin, ymin)
        render!(c, mirror_box, LAYER800_MARKER)
    end

    return c
end

function test(; side::Symbol = :right, add_right_pi::Bool = true)
    # Full left half has the single shared 5 GHz bus.
    left_half = _build_half_cell(;
        side = side,
        add_right_pi = add_right_pi,
        show_lambda2_meander = true,
        cellname = "left_half_with_single_bus",
        render_layout_boxes = true,
        layout_box_center_x = 2029µm,
        layout_box_center_y = 868µm,  # y range: -1700 µm to +3300 µm
    )

    # Mirrored right half keeps the qubit/PI/readout but suppresses the bus.
    right_half = _build_half_cell(;
        side = side,
        add_right_pi = add_right_pi,
        show_lambda2_meander = false,
        cellname = "right_half_no_bus_before_mirror",
        render_layout_boxes = false,
    )

    c = Cell("test_260602_Qubit_Test2222", nm)
    addref!(c, left_half)

    # True left/right mirror: xrefl + rot=π.
    # Tune this only for the gap/overlap between the single bus end and the right PI/capacitor.
    x_symmetry_offset = 4062µm
    addref!(c, right_half, Point(x_symmetry_offset, 0µm); xrefl = true, rot = π)

    # Add requested layer 800 marker boxes after both halves are placed,
    # so the coordinates are in the final top-cell coordinate system.
    _render_layer800_marker_boxes!(c; x_mirror_offset = x_symmetry_offset)

    flatten!(c)

    outdir = joinpath(@__DIR__, "..", "..", "outputs")
    mkpath(outdir)
    save(joinpath(outdir, "260605_Qubit_Final2.gds"), c)

    return c
end

function test_right()
    return test(; side = :right)
end

function test_left()
    return test(; side = :left)
end

end # module
