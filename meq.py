"""meq.py -- metal equivalent of a unit, with the map's economy as parameters (user 2026-11-25).

Same model as bar_framework/unit_value.lua: a unit is worth what it takes to make one per second -- mexes for its metal, winds for its
energy, nanos for its build time -- with the mex / wind / nano prices solved together (A p = LAMBDA p).  Value = m + e / E_PER_M + bt / BT_PER_M.
A map with weaker wind or richer metal changes the rates:

    import meq
    M = meq.Meq(mex_rate=2.37, wind_rate=25, nano_bp=200)       # Full Metal Plate (defaults)
    M.value(m, e, bt); M.energy_per_metal; M.bt_per_metal
    meq.Meq.legacy()                                            # metal + energy / 70, build time ignored (the old arena cost)
    meq.Meq(energy_per_metal=20)                                # fix the ratios by hand (bt_per_metal=... likewise)
"""
BASE = {"mex": (50.0, 500.0, 1870.0), "wind": (43.0, 175.0, 1680.0), "nano": (230.0, 3200.0, 5300.0)}   # cormex / corwin / cornanotc: m, e, bt


class Meq:
    def __init__(self, mex_rate=2.37, wind_rate=25.0, nano_bp=200.0, energy_per_metal=None, bt_per_metal=None, base=None):
        self.mex_rate, self.wind_rate, self.nano_bp = mex_rate, wind_rate, nano_bp
        b = base or BASE
        A = [[b[k][0] / mex_rate, b[k][1] / wind_rate, b[k][2] / nano_bp] for k in ("mex", "wind", "nano")]
        p, lam = [1.0, 1.0, 1.0], 1.0
        for _ in range(300):
            q = [sum(A[i][j] * p[j] for j in range(3)) for i in range(3)]
            lam = q[0] / p[0]
            p = [x / q[0] for x in q]
        self.lam = lam
        pm, pe, pb = p[0] / mex_rate, p[1] / wind_rate, p[2] / nano_bp
        self.energy_per_metal = energy_per_metal or pm / pe
        self.bt_per_metal = bt_per_metal or pm / pb
        self.legacy_mode = False

    @classmethod
    def legacy(cls):
        m = cls()
        m.energy_per_metal, m.bt_per_metal, m.legacy_mode = 70.0, 1e18, True
        return m

    def value(self, metal, energy, build_time=0.0):
        return metal + energy / self.energy_per_metal + build_time / self.bt_per_metal

    def describe(self):
        if self.legacy_mode:
            return "meq: legacy metal + energy / 70"
        return (f"meq: mex {self.mex_rate} m/s, wind {self.wind_rate} e/s, nano {self.nano_bp} bp -> 1 metal = "
                f"{self.energy_per_metal:.2f} energy = {self.bt_per_metal:.2f} build time (lambda {self.lam:.0f} s)")

    @classmethod
    def from_args(cls, a):
        if getattr(a, "meq", "model") == "legacy":
            return cls.legacy()
        return cls(a.mex_rate, a.wind_rate, a.nano_bp, a.energy_per_metal, a.bt_per_metal)
