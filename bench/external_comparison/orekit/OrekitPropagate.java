// OrekitPropagate.java: propagate initial states with Orekit (an independent reference
// for the engine's orbital physics; bench/external_comparison/orekit/run.sh).
//
// stdin, one case a line:  id model x y z vx vy vz seconds [rho0 h0_m hscale_m]
//   model: two_body | j2 | j2_drag   (SI units; an inertial frame, EME2000)
//          j2_burn: J2 and a burn from the start: ... seconds thrust_n isp_s burn_s, along the
//          velocity (the TNW frame's T axis), the mass falling with g0 9.80665
// stdout, one line a case:  id x y z vx vy vz
//
// The force models are set to the engine's: mu 3.986004418e14, Re 6378137 m, J2
// 1.08262668e-3 about the frame's Z axis (Orekit's J2OnlyPerturbation, the body frame the
// inertial frame itself, as the engine has it); drag 1/2 rho v^2 Cd A / m with Cd 2.2,
// A 4 m^2, m 800 kg, an exponential atmosphere on a sphere of radius Re, not rotating
// (the engine ignores the atmosphere's rotation). Integration: Dormand-Prince 8(5,3),
// position tolerance 1e-6 m.
import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.util.Locale;
import org.hipparchus.geometry.euclidean.threed.Vector3D;
import org.hipparchus.ode.nonstiff.DormandPrince853Integrator;
import org.orekit.attitudes.LofOffset;
import org.orekit.bodies.OneAxisEllipsoid;
import org.orekit.forces.maneuvers.ConstantThrustManeuver;
import org.orekit.frames.LOFType;
import org.orekit.forces.drag.DragForce;
import org.orekit.forces.drag.IsotropicDrag;
import org.orekit.forces.gravity.J2OnlyPerturbation;
import org.orekit.frames.Frame;
import org.orekit.frames.FramesFactory;
import org.orekit.models.earth.atmosphere.SimpleExponentialAtmosphere;
import org.orekit.orbits.CartesianOrbit;
import org.orekit.orbits.OrbitType;
import org.orekit.propagation.SpacecraftState;
import org.orekit.propagation.ToleranceProvider;
import org.orekit.propagation.numerical.NumericalPropagator;
import org.orekit.time.AbsoluteDate;
import org.orekit.time.TimeScalesFactory;
import org.orekit.utils.PVCoordinates;

public class OrekitPropagate {
    static final double MU = 3.986004418e14, RE = 6378137.0, J2 = 1.08262668e-3;
    static final double CD = 2.2, AREA = 4.0, MASS = 800.0;

    public static void main(String[] args) throws Exception {
        Frame eci = FramesFactory.getEME2000();
        AbsoluteDate t0 = new AbsoluteDate(2027, 1, 1, 0, 0, 0.0, TimeScalesFactory.getTAI());
        BufferedReader in = new BufferedReader(new InputStreamReader(System.in));
        String line;
        while ((line = in.readLine()) != null) {
            String[] f = line.trim().split("\\s+");
            if (f.length < 9) continue;
            String id = f[0], model = f[1];
            Vector3D r = new Vector3D(d(f[2]), d(f[3]), d(f[4]));
            Vector3D v = new Vector3D(d(f[5]), d(f[6]), d(f[7]));
            double secs = d(f[8]);
            CartesianOrbit orbit = new CartesianOrbit(new PVCoordinates(r, v), eci, t0, MU);
            double[][] tol = ToleranceProvider.getDefaultToleranceProvider(1.0e-6).getTolerances(orbit, OrbitType.CARTESIAN);
            DormandPrince853Integrator integ = new DormandPrince853Integrator(1.0e-3, 300.0, tol[0], tol[1]);
            NumericalPropagator p = new NumericalPropagator(integ);
            p.setOrbitType(OrbitType.CARTESIAN);
            p.setInitialState(new SpacecraftState(orbit).withMass(MASS));
            if (!model.equals("two_body")) p.addForceModel(new J2OnlyPerturbation(MU, RE, J2, eci));
            if (model.equals("j2_burn"))
                p.addForceModel(new ConstantThrustManeuver(t0, d(f[11]), d(f[9]), d(f[10]),
                                                           new LofOffset(eci, LOFType.TNW), Vector3D.PLUS_I));
            if (model.equals("j2_drag")) {
                OneAxisEllipsoid sphere = new OneAxisEllipsoid(RE, 0.0, eci);
                p.addForceModel(new DragForce(new SimpleExponentialAtmosphere(sphere, d(f[9]), d(f[10]), d(f[11])),
                                              new IsotropicDrag(AREA, CD)));
            }
            PVCoordinates pv = p.propagate(t0.shiftedBy(secs)).getPVCoordinates(eci);
            System.out.println(String.format(Locale.ROOT, "%s %.6f %.6f %.6f %.9f %.9f %.9f", id,
                pv.getPosition().getX(), pv.getPosition().getY(), pv.getPosition().getZ(),
                pv.getVelocity().getX(), pv.getVelocity().getY(), pv.getVelocity().getZ()));
        }
    }

    static double d(String s) { return Double.parseDouble(s); }
}
