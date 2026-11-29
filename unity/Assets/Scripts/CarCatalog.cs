using UnityEngine;
using System.Collections.Generic;

/// <summary>
/// Car catalogue for the Unity port. Internal IDs must never change
/// (they match Godot's car_catalog.gd). Display names are slightly
/// distorted per product decision. Specs mirror the Godot build where
/// available; non-Bugatti numbers are placeholders until supplied.
/// </summary>
public static class CarCatalog
{
    public class Spec
    {
        public string id;                // internal id, never change
        public string displayName;       // slightly distorted display name
        public int priceCr;              // credits, 0 = starting car
        public string glbFileName;       // StreamingAssets/Cars/<file>
        public string audioBank;         // StreamingAssets/Audio/<bank>
        public float massKg;
        public float[] gearRatios;
        public float reverseRatio = 3.0f;
        public float finalDrive = 2.671f;
        public float idleRpm = 950f;
        public float redlineRpm = 7100f;
        public float shiftUpRpm = 5800f;
        public float shiftDownRpm = 2600f;
        public float wheelRadius = 0.340f;
        public float wheelbase = 2.724f;
        public float trackFront = 1.754f;
        public float trackRear = 1.679f;
        public float dragArea = 0.69f;
        public float lateralGrip = 9.5f;
        public float nitroTorqueMult = 1.45f;
        public float downforceCoef = 3.1f;
        public bool unlocked;            // prototype: all unlocked except LFS-missing
        public bool available;           // false while the GLB is an LFS pointer
    }

    /// <summary>All catalogue entries, in showroom order.</summary>
    public static readonly List<Spec> All = new()
    {
        new Spec
        {
            id = "bugatti_chiron_super_sport",
            displayName = "Bygatti Shiron Super Sport",
            priceCr = 350_000,
            glbFileName = "bugatti_chiron_super_sport.glb",
            audioBank = "bugatti_chiron",
            massKg = 1975f,
            gearRatios = { 3.20f, 2.188f, 1.583f, 1.167f, 0.881f, 0.690f, 0.542f },
            reverseRatio = 3.0f,
            finalDrive = 2.671f,
            idleRpm = 950f,
            redlineRpm = 7100f,
            shiftUpRpm = 5800f,
            shiftDownRpm = 2600f,
            wheelRadius = 0.340f,
            wheelbase = 2.724f,
            trackFront = 1.754f,
            trackRear = 1.679f,
            dragArea = 0.69f,
            lateralGrip = 9.5f,
            nitroTorqueMult = 1.45f,
            downforceCoef = 3.1f,
            unlocked = true,
            available = true, // committed in git
        },
        new Spec
        {
            id = "audi_r8_v10_plus",
            displayName = "Audo R8 V10 plus",
            priceCr = 50_000,
            glbFileName = "audi_r8_v10_plus.glb",
            audioBank = "audi_r8",
            massKg = 1720f,
            gearRatios = { 2.90f, 2.05f, 1.45f, 1.05f, 0.82f, 0.65f, 0.52f },
            reverseRatio = 3.2f,
            finalDrive = 3.15f,
            idleRpm = 850f,
            redlineRpm = 8250f,
            shiftUpRpm = 7600f,
            shiftDownRpm = 2800f,
            wheelRadius = 0.335f,
            wheelbase = 2.650f,
            trackFront = 1.620f,
            trackRear = 1.590f,
            dragArea = 0.62f,
            lateralGrip = 9.0f,
            nitroTorqueMult = 1.35f,
            downforceCoef = 2.4f,
            unlocked = true,
            available = false, // git-ignored until sync; enable after git lfs pull + sync
        },
        new Spec
        {
            id = "chevrolet_camaro_ss",
            displayName = "Chevrole Kamaro SS",
            priceCr = 95_000,
            glbFileName = "chevrolet_camaro_ss.glb",
            audioBank = "camaro_ss",
            massKg = 1780f,
            gearRatios = { 2.66f, 1.78f, 1.30f, 1.00f, 0.80f, 0.63f, 0.50f },
            reverseRatio = 2.90f,
            finalDrive = 3.45f,
            idleRpm = 800f,
            redlineRpm = 6500f,
            shiftUpRpm = 6000f,
            shiftDownRpm = 2400f,
            wheelRadius = 0.355f,
            wheelbase = 2.830f,
            trackFront = 1.600f,
            trackRear = 1.620f,
            dragArea = 0.72f,
            lateralGrip = 8.5f,
            nitroTorqueMult = 1.30f,
            downforceCoef = 2.0f,
            unlocked = true,
            available = false,
        },
        new Spec
        {
            id = "mercedes_560_sel",
            displayName = "Mercedez-Bens 560 SEL",
            priceCr = 160_000,
            glbFileName = "mercedes_benz_560_sel.glb",
            audioBank = "mercedes_560_sel",
            massKg = 1950f,
            gearRatios = { 2.45f, 1.85f, 1.30f, 1.00f, 0.78f, 0.62f, 0.50f },
            reverseRatio = 2.70f,
            finalDrive = 3.05f,
            idleRpm = 700f,
            redlineRpm = 5800f,
            shiftUpRpm = 5400f,
            shiftDownRpm = 2200f,
            wheelRadius = 0.350f,
            wheelbase = 2.950f,
            trackFront = 1.580f,
            trackRear = 1.600f,
            dragArea = 0.70f,
            lateralGrip = 8.0f,
            nitroTorqueMult = 1.25f,
            downforceCoef = 1.8f,
            unlocked = true,
            available = false,
        },
        new Spec
        {
            id = "shelby_gt500",
            displayName = "Shelby GT500",
            priceCr = 0, // starting car
            glbFileName = "mustang.glb", // Mustang lives in Git LFS; not shipped in git
            audioBank = "shelby",
            massKg = 1860f,
            gearRatios = { 2.60f, 1.75f, 1.25f, 1.00f, 0.82f, 0.66f, 0.52f },
            reverseRatio = 2.80f,
            finalDrive = 3.30f,
            idleRpm = 750f,
            redlineRpm = 6200f,
            shiftUpRpm = 5800f,
            shiftDownRpm = 2300f,
            wheelRadius = 0.345f,
            wheelbase = 2.720f,
            trackFront = 1.590f,
            trackRear = 1.610f,
            dragArea = 0.74f,
            lateralGrip = 8.2f,
            nitroTorqueMult = 1.28f,
            downforceCoef = 1.9f,
            unlocked = true,
            available = false, // LFS pointer - run `git lfs pull` + sync to enable
        },
    };

    public static Spec Get(string id)
    {
        foreach (var s in All)
            if (s.id == id) return s;
        return null;
    }

    public static Spec Default => All[0]; // Bugatti for prototype
}
