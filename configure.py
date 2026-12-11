#!/usr/bin/env python
import os, re, sys, shutil, subprocess

# The offline shader validator needs moderngl (headless llvmpipe/EGL), which is
# installed under the 3.13 interpreter on this host — not the system python3.
# configure.py uses sys.executable for the CMake build/run steps (fine there) but
# pins python3.13 explicitly for the validator so it fails fast at *any* entry
# point rather than mid-game with "No module named 'moderngl'".
# The offline shader validator needs moderngl with a headless EGL context. On
# this host it lives in a project-local venv (.venv-tools). Prefer that; fall
# back to $PHX_VALIDATOR_PY, then python3, then the old python3.13 pin.
def _validator_py():
    here = os.path.dirname(os.path.abspath(__file__))
    venv = os.path.join(here, '.venv-tools', 'bin', 'python')
    if os.path.exists(venv):
        return venv
    return os.environ.get('PHX_VALIDATOR_PY', 'python3')

VALIDATOR_PY = _validator_py()

def current_glsl_version():
    # Parse the version the engine actually compiles with (single source of truth).
    try:
        with open(os.path.join('libphx', 'src', 'Shader.cpp')) as f:
            m = re.search(r'"#version\s+(\d+)', f.read())
            if m:
                return m.group(1)
    except Exception:
        pass
    return '330'

def run_shader_tests():
    print('[configure.py] Validating GLSL shaders (offline compile+link)')
    exe = os.path.join('tools', 'validate_glsl.py')
    if not os.path.exists(exe):
        print('[configure.py] No tools/validate_glsl.py found - skipping')
        return 0
    return subprocess.run([VALIDATOR_PY, exe, current_glsl_version()]).returncode

def run_ring_edge_tests():
    print('[configure.py] Validating UI ring quad-edge transparency')
    exe = os.path.join('tools', 'validate_ring_edge.py')
    if not os.path.exists(exe):
        print('[configure.py] No tools/validate_ring_edge.py found - skipping')
        return 0
    return subprocess.run([VALIDATOR_PY, exe]).returncode


def run_bytes_tests():
    print('[configure.py] Validating Bytes LZ4 round-trip (safe decompress)')
    exe = os.path.join('tools', 'validate_bytes.lua')
    if not os.path.exists(exe):
        print('[configure.py] No tools/validate_bytes.lua found - skipping')
        return 0
    # Prefer the vendored LuaJIT (now OpenResty rolling) for reproducibility
    luajit = os.path.join('libphx', 'ext', 'bin', 'linux64', 'luajit')
    if not os.path.exists(luajit):
        luajit = 'luajit'
    return subprocess.run([luajit, exe]).returncode

def run_drawbatch_tests():
    print('[configure.py] Validating DrawBatch grouping (consecutive-run, order-preserving)')
    exe = os.path.join('tools', 'validate_drawbatch.lua')
    if not os.path.exists(exe):
        print('[configure.py] No tools/validate_drawbatch.lua found - skipping')
        return 0
    luajit = os.path.join('libphx', 'ext', 'bin', 'linux64', 'luajit')
    if not os.path.exists(luajit):
        luajit = 'luajit'
    return subprocess.run([luajit, exe]).returncode

def run_immdraw_tests():
    print('[configure.py] Validating immediate-draw batch run signature (ImmBatch_KeyMatch)')
    exe = os.path.join('tools', 'validate_immdraw.lua')
    if not os.path.exists(exe):
        print('[configure.py] No tools/validate_immdraw.lua found - skipping')
        return 0
    luajit = os.path.join('libphx', 'ext', 'bin', 'linux64', 'luajit')
    if not os.path.exists(luajit):
        luajit = 'luajit'
    return subprocess.run([luajit, exe]).returncode

def run_billboard_math_tests():
    print('[configure.py] Validating billboard vertex-shader edge guards')
    exe = os.path.join('tools', 'validate_billboard_math.lua')
    if not os.path.exists(exe):
        print('[configure.py] No tools/validate_billboard_math.lua found - skipping')
        return 0
    luajit = os.path.join('libphx', 'ext', 'bin', 'linux64', 'luajit')
    if not os.path.exists(luajit):
        luajit = 'luajit'
    return subprocess.run([luajit, exe]).returncode

def run_shadow_quality_tests():
    print('[configure.py] Validating shadow-quality master enum mapping')
    exe = os.path.join('tools', 'validate_shadow_quality.lua')
    if not os.path.exists(exe):
        print('[configure.py] No tools/validate_shadow_quality.lua found - skipping')
        return 0
    luajit = os.path.join('libphx', 'ext', 'bin', 'linux64', 'luajit')
    if not os.path.exists(luajit):
        luajit = 'luajit'
    return subprocess.run([luajit, exe]).returncode

def run_ship_movement_tests():
    print('[configure.py] Validating ship speed/acceleration vs hull size and cargo')
    exe = os.path.join('tools', 'validate_ship_movement.lua')
    if not os.path.exists(exe):
        print('[configure.py] No tools/validate_ship_movement.lua found - skipping')
        return 0
    luajit = os.path.join('libphx', 'ext', 'bin', 'linux64', 'luajit')
    if not os.path.exists(luajit):
        luajit = 'luajit'
    return subprocess.run([luajit, exe]).returncode

def run_npc_tests():
    print('[configure.py] Validating NPC identity and lifecycle')
    luajit = os.path.join('libphx', 'ext', 'bin', 'linux64', 'luajit')
    if not os.path.exists(luajit):
        luajit = 'luajit'
    result = 0
    for exe in [os.path.join('tools', 'validate_npc_identity.lua'),
                os.path.join('tools', 'validate_npc_lifecycle.lua'),
                os.path.join('tools', 'validate_npc_policy.lua'),
                os.path.join('tools', 'validate_npc_jobs.lua'),
                os.path.join('tools', 'validate_npc_safety.lua'),
                os.path.join('tools', 'validate_npc_cooperation.lua'),
                os.path.join('tools', 'validate_npc_communication.lua'),
                os.path.join('tools', 'validate_npc_trade.lua'),
                os.path.join('tools', 'validate_npc_save.lua'),
                os.path.join('tools', 'validate_npc_actions.lua'),
                os.path.join('tools', 'validate_control_delta.lua'),
                os.path.join('tools', 'validate_camera_bracket.lua'),
                os.path.join('tools', 'validate_hud_lifecycle.lua'),
                os.path.join('tools', 'validate_docking.lua'),
                os.path.join('tools', 'validate_cargo.lua'),
                os.path.join('tools', 'validate_deposits.lua'),
                os.path.join('tools', 'validate_stable_id.lua'),
                os.path.join('tools', 'validate_tombstones.lua'),
                os.path.join('tools', 'validate_asteroid_tombstones.lua'),
                os.path.join('tools', 'validate_asteroid_fingerprints.lua'),
                os.path.join('tools', 'validate_module_identity.lua'),
                os.path.join('tools', 'validate_phase1_roster.lua'),
                os.path.join('tools', 'validate_npc_travel.lua'),
                os.path.join('tools', 'validate_npc_perception.lua'),
                os.path.join('tools', 'validate_npc_avoid.lua'),
                os.path.join('tools', 'validate_npc_defend.lua'),
                os.path.join('tools', 'validate_npc_regroup.lua'),
                os.path.join('tools', 'validate_shield.lua'),
                os.path.join('tools', 'validate_explosion_fx.lua'),
                os.path.join('tools', 'validate_progression_wallet.lua'),
                os.path.join('tools', 'validate_ship_equipment.lua'),
                os.path.join('tools', 'validate_equipment_runtime.lua'),
                os.path.join('tools', 'validate_ship_loadout.lua'),
                os.path.join('tools', 'validate_phase2_services.lua'),
                os.path.join('tools', 'validate_dock_services.lua'),
                os.path.join('tools', 'validate_npc_progression.lua'),
                os.path.join('tools', 'validate_knowledge.lua'),
                os.path.join('tools', 'validate_startup_field.lua'),
                os.path.join('tools', 'validate_player_mining.lua'),
                os.path.join('tools', 'validate_stop_action.lua'),
                os.path.join('tools', 'validate_scan_action.lua'),
                os.path.join('tools', 'validate_scan_effect.lua'),
                os.path.join('tools', 'validate_npc_scanning.lua'),
                os.path.join('tools', 'validate_npc_population.lua'),
                os.path.join('tools', 'validate_patrol_action.lua'),
                os.path.join('tools', 'validate_ship_archetypes.lua'),
                os.path.join('tools', 'validate_ship_generator_profile.lua'),
                os.path.join('tools', 'validate_ship_type_fallback.lua'),
                os.path.join('tools', 'validate_radar.lua'),
                os.path.join('tools', 'validate_target_info.lua'),
                os.path.join('tools', 'validate_wormhole_targeting.lua'),
                os.path.join('tools', 'validate_registry_scanner.lua'),
                os.path.join('tools', 'validate_mining_beam.lua'),
                os.path.join('tools', 'validate_npc_panel.lua'),
                os.path.join('tools', 'validate_capital_ship.lua'),
                os.path.join('tools', 'validate_holo_layout.lua'),
                os.path.join('tools', 'validate_holo_input.lua'),
                os.path.join('tools', 'validate_holo_renderer.lua'),
                os.path.join('tools', 'validate_holo_field.lua'),
                os.path.join('tools', 'validate_holo_provider.lua'),
                os.path.join('tools', 'validate_holo_preview.lua'),
                os.path.join('tools', 'validate_holo_view.lua'),
                os.path.join('tools', 'validate_view_profile.lua'),
                os.path.join('tools', 'validate_ship_provider.lua'),
                os.path.join('tools', 'validate_interaction_provider.lua'),
                os.path.join('tools', 'validate_transactions.lua'),
                os.path.join('tools', 'validate_holo_commands.lua'),
                os.path.join('tools', 'validate_holo_info.lua'),
                os.path.join('tools', 'validate_holo_demo.lua'),
                os.path.join('tools', 'validate_startup_placement.lua')]:
        if os.path.exists(exe):
            result |= subprocess.run([luajit, exe]).returncode
        else:
            print(f'[configure.py] No {exe} found - skipping')
    return result

def run_renderqueue_tests():
    print('[configure.py] Validating RenderJobQueue threading (barrier, order, shutdown)')
    exe = os.path.join('tools', 'validate_renderqueue.lua')
    if not os.path.exists(exe):
        print('[configure.py] No tools/validate_renderqueue.lua found - skipping')
        return 0
    luajit = os.path.join('libphx', 'ext', 'bin', 'linux64', 'luajit')
    if not os.path.exists(luajit):
        luajit = 'luajit'
    return subprocess.run([luajit, exe]).returncode

def run_frustum_tests():
    print('[configure.py] Validating view-frustum culling geometry')
    exe = os.path.join('tools', 'validate_frustum.lua')
    if not os.path.exists(exe):
        print('[configure.py] No tools/validate_frustum.lua found - skipping')
        return 0
    luajit = os.path.join('libphx', 'ext', 'bin', 'linux64', 'luajit')
    if not os.path.exists(luajit):
        luajit = 'luajit'
    return subprocess.run([luajit, exe]).returncode

def run_spacefield_tests():
    print('[configure.py] Validating the procedural SpaceField contract')
    exe = os.path.join('tools', 'validate_spacefield.lua')
    if not os.path.exists(exe):
        print('[configure.py] No tools/validate_spacefield.lua found - skipping')
        return 0
    luajit = os.path.join('libphx', 'ext', 'bin', 'linux64', 'luajit')
    if not os.path.exists(luajit):
        luajit = 'luajit'
    return subprocess.run([luajit, exe]).returncode

def run_sector_tests():
    print('[configure.py] Validating the universe sector graph')
    exe = os.path.join('tools', 'validate_sectors.lua')
    if not os.path.exists(exe):
        print('[configure.py] No tools/validate_sectors.lua found - skipping')
        return 0
    luajit = os.path.join('libphx', 'ext', 'bin', 'linux64', 'luajit')
    if not os.path.exists(luajit):
        luajit = 'luajit'
    return subprocess.run([luajit, exe]).returncode


def run_region_tests():
    print('[configure.py] Validating the region layout and boundary contract')
    exe = os.path.join('tools', 'validate_regions.lua')
    if not os.path.exists(exe):
        print('[configure.py] No tools/validate_regions.lua found - skipping')
        return 0
    luajit = os.path.join('libphx', 'ext', 'bin', 'linux64', 'luajit')
    if not os.path.exists(luajit):
        luajit = 'luajit'
    return subprocess.run([luajit, exe]).returncode

def run_sdl_tests():
    print('[configure.py] Validating SDL pkg/header/init + input wiring')
    rc = 0
    for exe in [os.path.join('tools','validate_sdl.py'),
                os.path.join('tools','validate_sdl_window.py'),
                os.path.join('tools','validate_sdl_input.py')]:
        if os.path.exists(exe):
            rc |= subprocess.run([VALIDATOR_PY, exe]).returncode
        else:
            print(f'[configure.py] No {exe} found - skipping')
    return rc

def run_nodegraph_tests():
    print('[configure.py] Validating NodeGraph logic (classification, zoom clamp, drill stack)')
    exe = os.path.join('tools', 'validate_nodegraph.lua')
    if not os.path.exists(exe):
        print('[configure.py] No tools/validate_nodegraph.lua found - skipping')
        return 0
    luajit = os.path.join('libphx', 'ext', 'bin', 'linux64', 'luajit')
    if not os.path.exists(luajit):
        luajit = 'luajit'
    return subprocess.run([luajit, exe]).returncode


def run_canvas_cursor_tests():
    print('[configure.py] Validating Canvas cursor visibility policy')
    exe = os.path.join('tools', 'validate_canvas_cursor.lua')
    if not os.path.exists(exe):
        print('[configure.py] No tools/validate_canvas_cursor.lua found - skipping')
        return 0
    luajit = os.path.join('libphx', 'ext', 'bin', 'linux64', 'luajit')
    if not os.path.exists(luajit):
        luajit = 'luajit'
    return subprocess.run([luajit, exe]).returncode

def run_hud_tests():
    print('[configure.py] Validating HUD reticle/turret parity (mouse vs gamepad)')
    exe = os.path.join('tools','validate_hud_reticle.lua')
    if not os.path.exists(exe):
        print('[configure.py] No tools/validate_hud_reticle.lua found - skipping')
        return 0
    luajit = os.path.join('libphx','ext','bin','linux64','luajit')
    if not os.path.exists(luajit):
        luajit = 'luajit'
    return subprocess.run([luajit, exe]).returncode

def run_ui_integration_test():
    exe = 'bin/lt64.exe' if os.name == 'nt' else 'bin/lt64r'
    if not os.path.exists(exe):
        print('[configure.py] No game binary found - skipping UI integration test')
        return 0
    print('[configure.py] Running UI integration test (main menu + market flow)')
    env = dict(os.environ)
    env['PHX_MUTE'] = '1'
    env['PHX_WINDOWED'] = '1'
    env['PHX_FIXED_SIZE'] = '1024,768'
    env['PHX_FIXED_DT'] = '0.016'
    env['PHX_UITEST'] = '1'
    out = ''
    try:
        p = subprocess.run([exe, 'LTheory'], env=env, timeout=60,
                          capture_output=True, text=True)
        out = p.stdout or ''
    except subprocess.TimeoutExpired as e:
        raw = e.stdout if e.stdout is not None else b''
        out = raw.decode('utf-8', 'replace') if isinstance(raw, bytes) else str(raw)
    if '[UITEST] FAIL:' in out or '[UITEST] ALL CHECKS PASSED' not in out:
        print('[configure.py] UI integration test FAILED')
        print(out[-500:])
        return 1
    print('[configure.py] UI integration test PASSED')
    return 0


def run_holo_integration_test():
    exe = 'bin/lt64.exe' if os.name == 'nt' else 'bin/lt64r'
    if not os.path.exists(exe):
        print('[configure.py] No game binary found - skipping Holo integration test')
        return 0
    print('[configure.py] Running HoloNodeDemo interaction test')
    env = dict(os.environ)
    env['PHX_MUTE'] = '1'
    env['PHX_WINDOWED'] = '1'
    env['PHX_FIXED_SIZE'] = '1280,800'
    env['PHX_FIXED_DT'] = '0.016'
    env['PHX_HOLOTEST'] = '1'
    out = ''
    returncode = None
    try:
        p = subprocess.run([exe, 'HoloNodeDemo'], env=env, timeout=40,
                          capture_output=True, text=True)
        returncode = p.returncode
        out = (p.stdout or '') + (getattr(p, 'stderr', '') or '')
    except subprocess.TimeoutExpired as e:
        for raw in (e.stdout, e.stderr):
            if raw is None:
                continue
            out += raw.decode('utf-8', 'replace') if isinstance(raw, bytes) else str(raw)
    if returncode != 0 or '[HOLOTEST] FAIL:' in out \
            or '[HOLOTEST] ALL CHECKS PASSED' not in out:
        print('[configure.py] Holo integration test FAILED')
        print(out[-500:])
        return 1
    for line in out.splitlines():
        if '[HOLOTEST]' in line:
            print(line)
    print('[configure.py] Holo integration test PASSED')
    return 0


def run_holo_live_integration_test():
    exe = 'bin/lt64.exe' if os.name == 'nt' else 'bin/lt64r'
    if not os.path.exists(exe):
        print('[configure.py] No game binary found - skipping live Holo integration test')
        return 0
    print('[configure.py] Running live Holo NodeGraph integration test')
    env = dict(os.environ)
    env['PHX_MUTE'] = '1'
    env['PHX_WINDOWED'] = '1'
    env['PHX_FIXED_SIZE'] = '1280,800'
    env['PHX_FIXED_DT'] = '0.016'
    env['PHX_HOLO_LIVE_TEST'] = '1'
    out = ''
    returncode = None
    try:
        p = subprocess.run([exe, 'LTheory'], env=env, timeout=60,
                          capture_output=True, text=True)
        returncode = p.returncode
        out = (p.stdout or '') + (getattr(p, 'stderr', '') or '')
    except subprocess.TimeoutExpired as e:
        for raw in (e.stdout, e.stderr):
            if raw is not None:
                out += raw.decode('utf-8', 'replace') if isinstance(raw, bytes) else str(raw)
    if returncode != 0 or '[HOLOLIVE] FAIL:' in out \
            or '[HOLOLIVE] ALL CHECKS PASSED' not in out:
        print('[configure.py] Live Holo integration test FAILED')
        print(out[-1200:])
        return 1
    for line in out.splitlines():
        if '[HOLOLIVE]' in line:
            print(line)
    print('[configure.py] Live Holo integration test PASSED')
    return 0


def run_ship_view_integration_test():
    exe = 'bin/lt64.exe' if os.name == 'nt' else 'bin/lt64r'
    if not os.path.exists(exe):
        print('[configure.py] No game binary found - skipping Ship View integration test')
        return 0
    print('[configure.py] Running Ship View integration test')
    env = dict(os.environ)
    env['PHX_MUTE'] = '1'
    env['PHX_WINDOWED'] = '1'
    env['PHX_FIXED_SIZE'] = '1280,800'
    env['PHX_FIXED_DT'] = '0.016'
    env['PHX_SHIPVIEW_TEST'] = '1'
    out = ''
    returncode = None
    try:
        p = subprocess.run([exe, 'LTheory'], env=env, timeout=60,
                          capture_output=True, text=True)
        returncode = p.returncode
        out = (p.stdout or '') + (getattr(p, 'stderr', '') or '')
    except subprocess.TimeoutExpired as e:
        for raw in (e.stdout, e.stderr):
            if raw is not None:
                out += raw.decode('utf-8', 'replace') if isinstance(raw, bytes) else str(raw)
    if returncode != 0 or '[SHIPVIEW] FAIL:' in out \
            or '[SHIPVIEW] ALL CHECKS PASSED' not in out:
        print('[configure.py] Ship View integration test FAILED')
        print(out[-1200:])
        return 1
    for line in out.splitlines():
        if '[SHIPVIEW]' in line:
            print(line)
    print('[configure.py] Ship View integration test PASSED')
    return 0


def run_interaction_integration_test():
    exe = 'bin/lt64.exe' if os.name == 'nt' else 'bin/lt64r'
    if not os.path.exists(exe):
        print('[configure.py] No game binary found - skipping Interaction View integration test')
        return 0
    print('[configure.py] Running Interaction View integration test')
    env = dict(os.environ)
    env['PHX_MUTE'] = '1'
    env['PHX_WINDOWED'] = '1'
    env['PHX_FIXED_SIZE'] = '1280,800'
    env['PHX_FIXED_DT'] = '0.016'
    env['PHX_INTERACT_TEST'] = '1'
    out = ''
    returncode = None
    try:
        p = subprocess.run([exe, 'LTheory'], env=env, timeout=60,
                          capture_output=True, text=True)
        returncode = p.returncode
        out = (p.stdout or '') + (getattr(p, 'stderr', '') or '')
    except subprocess.TimeoutExpired as e:
        for raw in (e.stdout, e.stderr):
            if raw is not None:
                out += raw.decode('utf-8', 'replace') if isinstance(raw, bytes) else str(raw)
    if returncode != 0 or '[INTERACT] FAIL:' in out \
            or '[INTERACT] ALL CHECKS PASSED' not in out:
        print('[configure.py] Interaction View integration test FAILED')
        print(out[-1200:])
        return 1
    for line in out.splitlines():
        if '[INTERACT]' in line:
            print(line)
    print('[configure.py] Interaction View integration test PASSED')
    return 0


def run_holo_runner_tests():
    print('[configure.py] Validating Holo integration runner status contracts')
    exe = os.path.join('tools', 'validate_holo_runner.py')
    if not os.path.exists(exe):
        print('[configure.py] No tools/validate_holo_runner.py found - skipping')
        return 0
    return subprocess.run([sys.executable, exe]).returncode


def run_tests():
    result = 0
    exe = os.path.join('build', 'test', 'lte_tests')
    env = dict(os.environ)
    if sys.platform != 'win32':
        # libphx has $ORIGIN RPATH (bin/libphx64r.so) so no LD_LIBRARY_PATH needed
        # at runtime; bin/ is kept for the legacy test harness. extbin/linux64 was
        # a stale FMOD/Bullet carrier (deleted 2026-08-28) — no longer emitted.
        paths = [os.path.join(os.getcwd(), 'bin')]
        existing = env.get('LD_LIBRARY_PATH', '')
        env['LD_LIBRARY_PATH'] = os.pathsep.join(paths + existing.split(os.pathsep) if existing else paths)
    print('[configure.py] Running LTE core unit tests')
    if os.path.exists(exe):
        result |= subprocess.run([exe], env=env).returncode
    else:
        print('[configure.py] No test executable found - skipping')
    result |= run_shader_tests()
    result |= run_ring_edge_tests()
    result |= run_bytes_tests()
    result |= run_drawbatch_tests()
    result |= run_immdraw_tests()
    result |= run_billboard_math_tests()
    result |= run_shadow_quality_tests()
    result |= run_ship_movement_tests()
    result |= run_npc_tests()
    result |= run_renderqueue_tests()
    result |= run_frustum_tests()
    result |= run_spacefield_tests()
    result |= run_region_tests()
    result |= run_sector_tests()
    result |= run_sdl_tests()
    result |= run_hud_tests()
    result |= run_nodegraph_tests()
    result |= run_canvas_cursor_tests()
    # Integration tests (require the game binary; run headlessly).
    result |= run_holo_runner_tests()
    result |= run_ui_integration_test()
    result |= run_holo_integration_test()
    result |= run_holo_live_integration_test()
    result |= run_ship_view_integration_test()
    result |= run_interaction_integration_test()
    return result

def validate_shaders():
    """Hard pre-flight gate: fail the build/run if any shader won't compile+link.

    Runs BEFORE producing anything so a broken .glsl never reaches runtime (where
    it would abort with no context). Returns 0 on success, non-zero on failure."""
    exe = os.path.join('tools', 'validate_glsl.py')
    if not os.path.exists(exe):
        print('[configure.py] No tools/validate_glsl.py found - skipping gate')
        return 0
    rc = subprocess.run([VALIDATOR_PY, exe, current_glsl_version()]).returncode
    if rc == 0:
        print('[configure.py] shader validation OK (offline compile+link)')
    else:
        print('[configure.py] FATAL: shader validation failed - refusing to build/run.', file=sys.stderr)
    return rc

# Main entry point

def main():
    try:
        os.mkdir('build')
    except Exception:
        pass
    if len(sys.argv) > 1:
        cmd = sys.argv[1]
        if cmd == 'clean':
            shutil.rmtree('bin', ignore_errors=True)
            shutil.rmtree('build', ignore_errors=True)
            return 0

        # Pre-flight gate for every command except clean. A failing validation is
        # fatal here so the user never ships a binary that crashes at first draw.
        if validate_shaders() != 0:
            sys.exit(1)

        if cmd == 'build':
            subprocess.call(['cmake', '--build', './build', '--config', 'RelWithDebInfo'])
        elif cmd == 'run':
            exe = 'bin/lt64.exe' if os.name == 'nt' else 'bin/lt64r'
            subprocess.call([exe] + sys.argv[2:])
        elif cmd == 'uitest':
            # Headless UI integration test (main menu + market flow).
            exe = 'bin/lt64.exe' if os.name == 'nt' else 'bin/lt64r'
            env = dict(os.environ)
            env['PHX_MUTE'] = '1'
            env['PHX_WINDOWED'] = '1'
            env['PHX_FIXED_SIZE'] = '1024,768'
            env['PHX_FIXED_DT'] = '0.016'
            env['PHX_UITEST'] = '1'
            p = None
            try:
                p = subprocess.run([exe, 'LTheory'], env=env, timeout=60,
                                  capture_output=True, text=True)
                out = p.stdout
            except subprocess.TimeoutExpired as e:
                raw = e.stdout if e.stdout is not None else b''
                out = raw.decode('utf-8', 'replace') if isinstance(raw, bytes) else str(raw)
            print(out)
            if '[UITEST] FAIL:' in out or '[UITEST] ALL CHECKS PASSED' not in out:
                print('[configure.py] UI test FAILED')
                sys.exit(1)
            print('[configure.py] UI test PASSED')
        elif cmd == 'test':
            return run_tests()
        else:
            subprocess.call(['cmake', '-S', './', '-B', './build'])
    else:
        # Default build
        if validate_shaders() != 0:
            sys.exit(1)
        subprocess.call(['cmake', '-S', './', '-B', './build'])

if __name__ == '__main__':
    sys.exit(main())
