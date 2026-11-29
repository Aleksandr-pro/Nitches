using UnityEngine;

/// <summary>
/// Chase camera with three switchable modes:
///   Chase — behind the car (classic chase cam)
///   Hood    — hood / bonnet view from the cockpit
///   Side    — side tracking view
/// Smooth position + FOV kick on speed. Called by HUD camera button
/// via CycleMode().
/// </summary>
[RequireComponent(typeof(Camera))]
public class ChaseCamera : MonoBehaviour
{
    public enum Mode { Chase, Hood, Side }

    public Transform Target;
    public VehicleController Vehicle;

    // offsets per mode, relative to the car root
    public Vector3 ChaseOffset = new Vector3(0f, 2.4f, -8.2f);
    public Vector3 HoodOffset = new Vector3(0f, 1.4f, 1.6f);
    public Vector3 SideOffset = new Vector3(2.2f, 1.9f, -3.0f);

    public float PositionDamp = 7f;
    public float LookAhead = 10f;
    public float RotationDamp = 6f;

    private Camera _cam;
    private Mode _mode = Mode.Chase;
    private Quaternion _targetLookRot;

    public Mode CurrentMode => _mode;

    private void Awake() => _cam = GetComponent<Camera>();

    public void CycleMode()
    {
        _mode = (Mode)(((int)_mode + 1) % 3);
        Debug.Log("[Nitches] Camera mode: " + _mode);
    }

    private void LateUpdate()
    {
        if (Target == null) return;

        Vector3 offset;
        switch (_mode)
        {
            case Mode.Hood: offset = HoodOffset; break;
            case Mode.Side: offset = SideOffset; break;
            default: offset = ChaseOffset; break;
        }

        Vector3 desired = Target.TransformPoint(offset);
        float t = 1f - Mathf.Exp(-PositionDamp * Time.deltaTime);
        transform.position = Vector3.Lerp(transform.position, desired, t);

        // look at a point ahead of the car
        Vector3 lookTarget = Target.position + Vector3.up * 1.0f + Target.forward * LookAhead;
        Quaternion desiredRot = Quaternion.LookRotation(lookTarget - transform.position, Vector3.up);
        float rt = 1f - Mathf.Exp(-RotationDamp * Time.deltaTime);
        transform.rotation = Quaternion.Slerp(transform.rotation, desiredRot, rt);

        if (Vehicle != null && _cam != null)
        {
            float targetFov = _mode == Mode.Hood ? 52f :
                Mathf.Lerp(62f, 78f, Mathf.Clamp01(Mathf.Abs(Vehicle.SpeedKmh) / 320f));
            _cam.fieldOfView = Mathf.Lerp(_cam.fieldOfView, targetFov, 1f - Mathf.Exp(-3f * Time.deltaTime));
        }
    }
}
