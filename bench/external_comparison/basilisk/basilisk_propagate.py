#!/usr/bin/env python3
"""basilisk_propagate.py WORKDIR: propagate initial states with Basilisk (an independent spacecraft-dynamics
framework, AVSLab) as a reference for the engine's orbital physics (bench/external_comparison/basilisk/run.sh).

stdin: the Orekit comparison's case lines,  id model x y z vx vy vz seconds [rho0 h0_m hscale_m]
  model: two_body | j2 | j2_drag   (j2_burn lines are skipped: a burn along the velocity needs an attitude
  controller in Basilisk, not set up here)
stdout: id x y z vx vy vz

Set to the engine's model: mu 3.986004418e14, Re 6378137 m, J2 1.08262668e-3 (a normalized degree-2 field
file with C20 = -J2/sqrt(5), written to WORKDIR), the Earth at the origin and not rotating (no ephemeris), so J2
is about the frame's Z axis; drag: Basilisk's exponential atmosphere and cannonball drag (Cd 2.2, 4 m^2, 800 kg).
Integration: RKF78, relative tolerance 1e-12, absolute $BSK_ABS_TOL (default 1e-6); the task step (how often the
modules, the atmosphere among them, update: the density is held over it) $BSK_TASK_S (default 60 s).
"""
import math, os, sys
from Basilisk.simulation import spacecraft, svIntegrators, exponentialAtmosphere, dragDynamicEffector
from Basilisk.utilities import SimulationBaseClass, macros, simIncludeGravBody

MU, RE, J2 = 3.986004418e14, 6378137.0, 1.08262668e-3
TASK_S = float(os.environ.get("BSK_TASK_S", "60"))
ABS_TOL = float(os.environ.get("BSK_ABS_TOL", "1e-6"))


def field_file(workdir):
    path = os.path.join(workdir, "engine_j2.csv")
    rows = [(0, 0, 1.0), (1, 0, 0.0), (1, 1, 0.0), (2, 0, -J2 / math.sqrt(5.0)), (2, 1, 0.0), (2, 2, 0.0)]
    with open(path, "w") as f:
        f.write(f"{RE!r},{MU!r},0.0,2,2,1,0.0,0.0\n")
        for n, m, c in rows:
            f.write(f"{n},{m},{c!r},0.0\n")
    return path


def propagate(model, r, v, secs, atm, field):
    sim = SimulationBaseClass.SimBaseClass()
    proc = sim.CreateNewProcess("p")
    proc.addTask(sim.CreateNewTask("t", macros.sec2nano(TASK_S)))
    sc = spacecraft.Spacecraft()
    sc.ModelTag = "sc"
    sc.hub.mHub = 800.0
    sc.hub.r_CN_NInit = list(r)
    sc.hub.v_CN_NInit = list(v)
    integ = svIntegrators.svIntegratorRKF78(sc)
    integ.setRelativeTolerance(1e-12)
    integ.setAbsoluteTolerance(ABS_TOL)
    sc.setIntegrator(integ)
    grav = simIncludeGravBody.gravBodyFactory()
    earth = grav.createEarth()
    earth.isCentralBody = True
    earth.mu = MU
    earth.radEquator = RE
    if model in ("j2", "j2_drag"):
        earth.useSphericalHarmonicsGravityModel(field, 2)
    grav.addBodiesTo(sc)
    sim.AddModelToTask("t", sc)
    if model == "j2_drag":
        rho0, h0, hs = atm
        a = exponentialAtmosphere.ExponentialAtmosphere()
        a.ModelTag = "atm"
        a.planetRadius = RE
        a.scaleHeight = hs
        a.baseDensity = rho0 * math.exp(h0 / hs)          # rho0 at h0, written as the density at altitude 0
        a.addSpacecraftToModel(sc.scStateOutMsg)
        d = dragDynamicEffector.DragDynamicEffector()
        d.ModelTag = "drag"
        d.coreParams.projectedArea = 4.0
        d.coreParams.dragCoeff = 2.2
        d.coreParams.comOffset = [0.0, 0.0, 0.0]
        d.atmoDensInMsg.subscribeTo(a.envOutMsgs[0])
        sc.addDynamicEffector(d)
        sim.AddModelToTask("t", a)
        sim.AddModelToTask("t", d)
    sim.InitializeSimulation()
    sim.ConfigureStopTime(macros.sec2nano(secs))
    sim.ExecuteSimulation()
    st = sc.scStateOutMsg.read()
    return list(st.r_BN_N), list(st.v_BN_N)


def main():
    workdir = sys.argv[1]
    field = field_file(workdir)
    for line in sys.stdin:
        w = line.split()
        if len(w) < 9 or w[1] == "j2_burn":
            continue
        cid, model = w[0], w[1]
        r = [float(x) for x in w[2:5]]
        v = [float(x) for x in w[5:8]]
        atm = [float(x) for x in w[9:12]] if model == "j2_drag" else None
        rf, vf = propagate(model, r, v, float(w[8]), atm, field)
        print(cid, " ".join(f"{x:.6f}" for x in rf), " ".join(f"{x:.9f}" for x in vf), flush=True)


if __name__ == "__main__":
    main()
