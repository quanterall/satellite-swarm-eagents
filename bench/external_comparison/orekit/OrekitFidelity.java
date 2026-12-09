// OrekitFidelity.java: how far the engine's simplified physics is from a full force model
// (bench/external_comparison/orekit/fidelity.sh). Not a check of the engine's integration
// (OrekitPropagate does that): here Orekit carries models the engine does not have.
//
// args: ORE_DATA_DIR; stdin, one case a line: id x y z vx vy vz seconds (EME2000, SI);
// stdout: id layer x y z vx vy vz, for each layer, each adding to the one before:
//   j2         J2 only (the engine's gravity: about the J2000 frame's Z axis)
//   j2_pole    J2 only, the same constants, about the Earth's real pole (ITRF, Earth orientation, IERS 2010):
//              the pole has moved from the J2000 axis since 2000 (precession, nutation)
//   zonal4     the EIGEN-6S field's zonal terms to degree 4 (J2-J4), in ITRF: the engine's zonal model as Orekit
//              has it (EIGEN-6S's own values and constants, the true pole with nutation)
//   field2     the EIGEN-6S field to degree and order 2 (C20, C22, S22: its own J2 and the equator's ellipticity), in ITRF
//   field4, field8  to degree and order 4, 8
//   field      to degree and order 70
//   sun_moon   + the Sun's and Moon's attraction (DE-440)
//   srp        + solar radiation pressure, Cr 1.5, 4 m^2, the Earth's shadow
//   drag_table + drag in the engine's own atmosphere (its density table, not rotating)
//   drag_msis  the same, but drag in NRLMSISE-00 with recorded space weather (CSSI), rotating with the Earth
// Epoch 2025-06-01T00:00:00 UTC; spacecraft 800 kg, Cd 2.2, 4 m^2.
import java.io.BufferedReader;
import java.io.File;
import java.io.InputStreamReader;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import org.hipparchus.CalculusFieldElement;
import org.hipparchus.geometry.euclidean.threed.FieldVector3D;
import org.hipparchus.geometry.euclidean.threed.Vector3D;
import org.hipparchus.ode.nonstiff.DormandPrince853Integrator;
import org.orekit.bodies.CelestialBodyFactory;
import org.orekit.bodies.OneAxisEllipsoid;
import org.orekit.data.DataContext;
import org.orekit.data.DirectoryCrawler;
import org.orekit.forces.ForceModel;
import org.orekit.forces.drag.DragForce;
import org.orekit.forces.drag.IsotropicDrag;
import org.orekit.forces.gravity.HolmesFeatherstoneAttractionModel;
import org.orekit.forces.gravity.J2OnlyPerturbation;
import org.orekit.forces.gravity.ThirdBodyAttraction;
import org.orekit.forces.gravity.potential.GravityFieldFactory;
import org.orekit.forces.radiation.IsotropicRadiationSingleCoefficient;
import org.orekit.forces.radiation.SolarRadiationPressure;
import org.orekit.frames.Frame;
import org.orekit.frames.FramesFactory;
import org.orekit.models.earth.atmosphere.Atmosphere;
import org.orekit.models.earth.atmosphere.NRLMSISE00;
import org.orekit.models.earth.atmosphere.data.CssiSpaceWeatherData;
import org.orekit.orbits.CartesianOrbit;
import org.orekit.orbits.OrbitType;
import org.orekit.propagation.SpacecraftState;
import org.orekit.propagation.ToleranceProvider;
import org.orekit.propagation.numerical.NumericalPropagator;
import org.orekit.time.AbsoluteDate;
import org.orekit.time.FieldAbsoluteDate;
import org.orekit.time.TimeScalesFactory;
import org.orekit.utils.Constants;
import org.orekit.utils.IERSConventions;
import org.orekit.utils.PVCoordinates;

public class OrekitFidelity {
    static final double MU = 3.986004418e14, RE = 6378137.0, J2 = 1.08262668e-3;
    static final double CD = 2.2, AREA = 4.0, MASS = 800.0, CR = 1.5;
    static final String[] LAYERS = {"j2", "j2_pole", "zonal4", "field2", "field4", "field8", "field", "sun_moon", "srp", "drag_table", "drag_msis"};

    /** The engine's density table (swarm_perturb:density/1), bands by altitude above a sphere, not rotating. */
    static final class TableAtmosphere implements Atmosphere {
        static final double[][] BANDS = {{1000, 3.019e-15, 268.00}, {900, 5.245e-15, 181.05}, {800, 1.170e-14, 124.64},
            {700, 3.614e-14, 88.667}, {600, 1.454e-13, 71.835}, {500, 6.967e-13, 63.822}, {450, 1.585e-12, 60.828},
            {400, 3.725e-12, 58.515}, {350, 9.518e-12, 53.298}, {300, 2.418e-11, 53.628}};
        final Frame frame;
        TableAtmosphere(Frame frame) { this.frame = frame; }
        public Frame getFrame() { return frame; }
        static double[] band(double h) {
            for (double[] b : BANDS) if (h >= b[0]) return b;
            return BANDS[BANDS.length - 1];
        }
        public double getDensity(AbsoluteDate date, Vector3D position, Frame f) {
            Vector3D p = f.getStaticTransformTo(frame, date).transformPosition(position);
            double h = (p.getNorm() - RE) / 1000.0;
            double[] b = band(h);
            return b[1] * Math.exp(-(h - b[0]) / b[2]);
        }
        public <T extends CalculusFieldElement<T>> T getDensity(FieldAbsoluteDate<T> date, FieldVector3D<T> position, Frame f) {
            FieldVector3D<T> p = f.getStaticTransformTo(frame, date).transformPosition(position);
            T h = p.getNorm().subtract(RE).divide(1000.0);
            double[] b = band(h.getReal());
            return h.subtract(b[0]).divide(-b[2]).exp().multiply(b[1]);
        }
    }

    public static void main(String[] args) throws Exception {
        DataContext.getDefault().getDataProvidersManager().addProvider(new DirectoryCrawler(new File(args[0])));
        Frame eci = FramesFactory.getEME2000();
        Frame itrf = FramesFactory.getITRF(IERSConventions.IERS_2010, false);
        AbsoluteDate t0 = new AbsoluteDate(2025, 6, 1, 0, 0, 0.0, TimeScalesFactory.getUTC());
        OneAxisEllipsoid earth = new OneAxisEllipsoid(Constants.WGS84_EARTH_EQUATORIAL_RADIUS, Constants.WGS84_EARTH_FLATTENING, itrf);
        BufferedReader in = new BufferedReader(new InputStreamReader(System.in));
        String line;
        while ((line = in.readLine()) != null) {
            String[] f = line.trim().split("\\s+");
            if (f.length < 8) continue;
            Vector3D r = new Vector3D(d(f[1]), d(f[2]), d(f[3])), v = new Vector3D(d(f[4]), d(f[5]), d(f[6]));
            double secs = d(f[7]);
            for (String layer : LAYERS) {
                List<ForceModel> forces = new ArrayList<>();
                int k = java.util.Arrays.asList(LAYERS).indexOf(layer);
                if (k == 0) forces.add(new J2OnlyPerturbation(MU, RE, J2, eci));
                else if (k == 1) forces.add(new J2OnlyPerturbation(MU, RE, J2, itrf));
                else if (k == 2) forces.add(new HolmesFeatherstoneAttractionModel(itrf, GravityFieldFactory.getNormalizedProvider(4, 0)));
                else {
                    int deg = k == 3 ? 2 : k == 4 ? 4 : k == 5 ? 8 : 70;
                    forces.add(new HolmesFeatherstoneAttractionModel(itrf, GravityFieldFactory.getNormalizedProvider(deg, deg)));
                }
                if (k >= 7) {
                    forces.add(new ThirdBodyAttraction(CelestialBodyFactory.getSun()));
                    forces.add(new ThirdBodyAttraction(CelestialBodyFactory.getMoon()));
                }
                if (k >= 8) forces.add(new SolarRadiationPressure(CelestialBodyFactory.getSun(), earth,
                                                                  new IsotropicRadiationSingleCoefficient(AREA, CR)));
                if (k == 9) forces.add(new DragForce(new TableAtmosphere(eci), new IsotropicDrag(AREA, CD)));
                if (k == 10) forces.add(new DragForce(new NRLMSISE00(new CssiSpaceWeatherData(CssiSpaceWeatherData.DEFAULT_SUPPORTED_NAMES),
                                                                    CelestialBodyFactory.getSun(), earth),
                                                     new IsotropicDrag(AREA, CD)));
                CartesianOrbit orbit = new CartesianOrbit(new PVCoordinates(r, v), eci, t0, MU);
                double[][] tol = ToleranceProvider.getDefaultToleranceProvider(1.0e-4).getTolerances(orbit, OrbitType.CARTESIAN);
                NumericalPropagator p = new NumericalPropagator(new DormandPrince853Integrator(1.0e-3, 300.0, tol[0], tol[1]));
                p.setOrbitType(OrbitType.CARTESIAN);
                p.setInitialState(new SpacecraftState(orbit).withMass(MASS));
                for (ForceModel fm : forces) p.addForceModel(fm);
                PVCoordinates pv = p.propagate(t0.shiftedBy(secs)).getPVCoordinates(eci);
                System.out.println(String.format(Locale.ROOT, "%s %s %.6f %.6f %.6f %.9f %.9f %.9f", f[0], layer,
                    pv.getPosition().getX(), pv.getPosition().getY(), pv.getPosition().getZ(),
                    pv.getVelocity().getX(), pv.getVelocity().getY(), pv.getVelocity().getZ()));
            }
        }
    }

    static double d(String s) { return Double.parseDouble(s); }
}
