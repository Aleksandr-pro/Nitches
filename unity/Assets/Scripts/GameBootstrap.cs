using UnityEngine;
using UnityEngine.EventSystems;

/// <summary>
/// Code-first bootstrap for the Unity port prototype: two-stage launch.
/// 1) CarSelector garage screen lets the player pick a car from CarCatalog.
/// 2) On choice, the spec (mass, gearing, audio bank, GLB) is applied to
///    the raycast vehicle and the chosen model loads via glTFast.
/// ANY empty scene becomes the game on Play. The editor setup menu still
/// creates a proper named scene for builds; it stays empty and this
/// bootstrap fills it.
/// </summary>
public class GameBootstrap : MonoBehaviour
{
    private const int CarLayer = 9;

    [RuntimeInitializeOnLoadMethod(RuntimeInitializeLoadType.AfterSceneLoad)]
    private static void Boot()
    {
        if (GameObject.Find("NitchesBootstrap") != null) return;
        var go = new GameObject("NitchesBootstrap");
        go.AddComponent<GameBootstrap>();
    }

    private Material Mat(Color color, float gloss = 0.25f)
    {
        var m = new Material(TestTrack.LitShader()) { color = color };
        if (m.HasProperty("_Glossiness")) m.SetFloat("_Glossiness", gloss);
        return m;
    }

    // --- runtime references ---
    private DriverInput _input;
    private VehicleController _vehicle;
    private Hud _hud;
    private EngineAudio _engineAudio;
    private CarModelLoader _loader;
    private WheelVisuals _visuals;
    private GameObject _fallback;
    private GameObject _carGo;
    private CarSelector _selector;
    private ChaseCamera _chaseCam;
    private CreditSystem _credits;
    private float _lastCarZ;
    private bool _gameStarted;

    private void Awake()
    {
        Time.fixedDeltaTime = 0.01f; // 100 Hz physics for the raycast suspension
        Application.targetFrameRate = 60;

        // --- light & sky ---
        var sunGo = new GameObject("Sun");
        var sun = sunGo.AddComponent<Light>();
        sun.type = LightType.Directional;
        sun.intensity = 2.4f;
        sun.shadows = LightShadows.Soft;
        sunGo.transform.rotation = Quaternion.Euler(52f, -32f, 0f);
        RenderSettings.ambientMode = UnityEngine.Rendering.AmbientMode.Flat;
        RenderSettings.ambientLight = new Color(0.38f, 0.44f, 0.52f);
        RenderSettings.fog = true;
        RenderSettings.fogColor = new Color(0.62f, 0.72f, 0.82f);
        RenderSettings.fogStartDistance = 350f;
        RenderSettings.fogEndDistance = 1600f;

        // --- input ---
        var inputGo = new GameObject("DriverInput");
        _input = inputGo.AddComponent<DriverInput>();

        // --- world ---
        var trackGo = new GameObject("TestTrack");
        TestTrack.Build(trackGo.transform);

        // --- car root (physics) --- always present, empty until chosen ---
        _carGo = new GameObject("PlayerCar");
        _carGo.layer = CarLayer;
        _carGo.transform.position = new Vector3(0f, 0.05f, -30f);
        _vehicle = _carGo.AddComponent<VehicleController>(); // Rigidbody auto-added
        _vehicle.GroundLayer = TestTrack.GroundLayer;
        _vehicle.SetIgnition(false); // start with engine off

        var bodyCol = _carGo.AddComponent<BoxCollider>();
        bodyCol.center = new Vector3(0f, 0.58f, 0f);
        bodyCol.size = new Vector3(1.86f, 0.62f, 4.62f);
        var cabinCol = _carGo.AddComponent<BoxCollider>();
        cabinCol.center = new Vector3(0f, 0.95f, -0.25f);
        cabinCol.size = new Vector3(1.58f, 0.5f, 2.1f);

        // --- fallback visuals (hidden when the GLB arrives) ---
        _fallback = new GameObject("FallbackBody");
        _fallback.transform.SetParent(_carGo.transform, false);
        var bodyMesh = GameObject.CreatePrimitive(PrimitiveType.Cube);
        bodyMesh.transform.SetParent(_fallback.transform, false);
        bodyMesh.transform.localPosition = new Vector3(0f, 0.55f, 0f);
        bodyMesh.transform.localScale = new Vector3(1.86f, 0.5f, 4.6f);
        bodyMesh.GetComponent<MeshRenderer>().sharedMaterial = Mat(new Color(0.55f, 0.06f, 0.05f), 0.6f);
        Destroy(bodyMesh.GetComponent<BoxCollider>());
        var cabinMesh = GameObject.CreatePrimitive(PrimitiveType.Cube);
        cabinMesh.transform.SetParent(_fallback.transform, false);
        cabinMesh.transform.localPosition = new Vector3(0f, 0.95f, -0.25f);
        cabinMesh.transform.localScale = new Vector3(1.58f, 0.45f, 2.1f);
        cabinMesh.GetComponent<MeshRenderer>().sharedMaterial = Mat(new Color(0.08f, 0.09f, 0.11f), 0.7f);
        Destroy(cabinMesh.GetComponent<BoxCollider>());

        // Fallback wheels wired through the same visuals system.
        _visuals = _carGo.AddComponent<WheelVisuals>();
        Transform[] pivots = new Transform[4];
        Transform[] spins = new Transform[4];
        var tyreMat = Mat(new Color(0.05f, 0.05f, 0.05f), 0.1f);
        for (int i = 0; i < 4; i++)
        {
            var pivot = new GameObject("FallbackPivot" + i);
            pivot.transform.SetParent(_carGo.transform, false);
            var spin = new GameObject("FallbackSpin" + i);
            spin.transform.SetParent(pivot.transform, false);
            var wheel = GameObject.CreatePrimitive(PrimitiveType.Cylinder);
            wheel.transform.SetParent(spin.transform, false);
            wheel.transform.localRotation = Quaternion.Euler(0f, 0f, 90f);
            wheel.transform.localScale = new Vector3(_vehicle.WheelRadius * 2f, 0.16f, _vehicle.WheelRadius * 2f);
            wheel.GetComponent<MeshRenderer>().sharedMaterial = tyreMat;
            Destroy(wheel.GetComponent<Collider>());
            pivots[i] = pivot.transform;
            spins[i] = spin.transform;
        }
        _visuals.Bind(_vehicle, pivots, spins);

        // --- camera ---
        var camGo = new GameObject("MainCamera");
        camGo.tag = "MainCamera";
        var cam = camGo.AddComponent<Camera>();
        cam.clearFlags = CameraClearFlags.SolidColor;
        cam.backgroundColor = new Color(0.53f, 0.68f, 0.84f);
        cam.farClipPlane = 2500f;
        cam.fieldOfView = 62f;
        camGo.AddComponent<AudioListener>();
        camGo.transform.position = new Vector3(0f, 2.4f, -38f);
        var chase = camGo.AddComponent<ChaseCamera>();
        chase.Target = _carGo.transform;
        chase.Vehicle = _vehicle;
        _chaseCam = chase;
        if (_hud != null) _hud.ChaseCam = chase;

        // --- credit system (persists across cars) ---
        var csGo = new GameObject("CreditSystem");
        _credits = csGo.AddComponent<CreditSystem>();

        // --- HUD + UI event system ---
        var esGo = new GameObject("EventSystem");
        esGo.AddComponent<EventSystem>();
        esGo.AddComponent<StandaloneInputModule>();

        var hudGo = new GameObject("Hud");
        _hud = hudGo.AddComponent<Hud>();
        _hud.Build(_input, _vehicle);

        // --- engine audio (recorded bank, set per car on choice) ---
        var audioGo = new GameObject("EngineAudio");
        audioGo.transform.SetParent(_carGo.transform, false);
        _engineAudio = audioGo.AddComponent<EngineAudio>();
        _engineAudio.Vehicle = _vehicle;
        _engineAudio.BankName = CarCatalog.Default.audioBank;

        // --- garage selector ---
        var selGo = new GameObject("CarSelector");
        _selector = selGo.AddComponent<CarSelector>();

        // --- start: show selector, default to Bugatti ---
        _selector.Show(OnCarChosen);
        _hud.SetStatus("UNITY PROTOTYPE 0.1.0 - GARAGE");
        Debug.Log("[Nitches] Bootstrap complete. Choose a car in the garage, then PLAY.");
    }

    private void Update()
    {
        // Re-layout HUD safe area on resize/orientation change
        if (_hud != null) _hud.KeepLayout();

        if (!_gameStarted || _vehicle == null) return;

        // Earn credits for forward distance driven.
        float dz = _vehicle.transform.position.z - _lastCarZ;
        if (dz > 0f && _credits != null)
            _credits.AddDistanceMeters(dz);
        _lastCarZ = _vehicle.transform.position.z;

        // Camera mode switch: C key or touch button on HUD.
        if (Input.GetKeyDown(KeyCode.C) && _chaseCam != null)
            _chaseCam.CycleMode();
    }

    /// <summary>Called when the player taps PLAY in the garage.</summary>
    private void OnCarChosen(CarCatalog.Spec spec)
    {
        // Apply physics spec to the raycast vehicle.
        _vehicle.MassKg = spec.massKg;
        _vehicle.GearRatios = spec.gearRatios;
        _vehicle.ReverseRatio = spec.reverseRatio;
        _vehicle.FinalDrive = spec.finalDrive;
        _vehicle.IdleRpm = spec.idleRpm;
        _vehicle.RedlineRpm = spec.redlineRpm;
        _vehicle.ShiftUpRpm = spec.shiftUpRpm;
        _vehicle.ShiftDownRpm = spec.shiftDownRpm;
        _vehicle.WheelRadius = spec.wheelRadius;
        _vehicle.Wheelbase = spec.wheelbase;
        _vehicle.TrackFront = spec.trackFront;
        _vehicle.TrackRear = spec.trackRear;
        _vehicle.DragArea = spec.dragArea;
        _vehicle.LateralGrip = spec.lateralGrip;
        _vehicle.NitroTorqueMult = spec.nitroTorqueMult;
        _vehicle.DownforceCoef = spec.downforceCoef;
        _vehicle.SetIgnition(false); // engine off for new car
        _vehicle.Gear = 0;
        _lastCarZ = _vehicle.transform.position.z;

        // Audio bank per car.
        _engineAudio.BankName = spec.audioBank;
        _engineAudio.ReloadBank(); // reload coroutine for new bank

        // Load the chosen GLB (fallback stays on failure).
        _hud.SetStatus("LOADING: " + spec.displayName);
        _loader = _carGo.AddComponent<CarModelLoader>();
        _loader.Load(spec.glbFileName, _vehicle, _visuals, _fallback, status =>
        {
            _hud.SetStatus(status);
            if (!string.IsNullOrEmpty(status) && status.Contains("FALLBACK"))
                _hud.SetStatus(status + " - drive with fallback");
        });

        _gameStarted = true;
        Debug.Log($"[Nitches] Car chosen: {spec.id} ({spec.displayName}), bank={spec.audioBank}");
    }
}
