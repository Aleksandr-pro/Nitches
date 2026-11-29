using UnityEngine;

/// <summary>
/// Простая кредитная система прототипа. Игрок зарабатывает CR за
/// пройденную дистанцию и тратит их в гараже на покупку машин.
/// Сохраняется в PlayerPrefs (временное, до этапа сохранений).
/// Внутренние ID машин не меняются — они совпадают с Godot.
/// </summary>
public class CreditSystem : MonoBehaviour
{
    public static CreditSystem Instance { get; private set; }

    public int Credits { get; private set; }

    private const string PrefKey = "nitches_credits_v1";
    private const string OwnedPrefix = "nitches_owned_";

    private float _distanceMeterAccum;

    private void Awake()
    {
        if (Instance != null && Instance != this)
        {
            Destroy(gameObject);
            return;
        }
        Instance = this;
        DontDestroyOnLoad(gameObject);
        Credits = PlayerPrefs.GetInt(PrefKey, 5000); // стартовый капитал на прототип
    }

    /// <summary>Начислить кредиты за пройденные метры (вызывается из FixedUpdate).</summary>
    public void AddDistanceMeters(float meters)
    {
        _distanceMeterAccum += meters;
        while (_distanceMeterAccum >= 50f) // 1 CR за каждые 50 м
        {
            _distanceMeterAccum -= 50f;
            Credits++;
        }
        PlayerPrefs.SetInt(PrefKey, Credits);
    }

    /// <summary>Машина уже куплена?</summary>
    public bool Owns(string carId)
    {
        return PlayerPrefs.GetInt(OwnedPrefix + carId, 0) == 1;
    }

    /// <summary>Купить машину. Возвращает true при успехе.</summary>
    public bool Buy(string carId, int priceCr)
    {
        if (Owns(carId)) return true;
        if (Credits < priceCr) return false;
        Credits -= priceCr;
        PlayerPrefs.SetInt(OwnedPrefix + carId, 1);
        PlayerPrefs.SetInt(PrefKey, Credits);
        return true;
    }

    public void ResetSave()
    {
        PlayerPrefs.DeleteKey(PrefKey);
        foreach (var s in CarCatalog.All)
            PlayerPrefs.DeleteKey(OwnedPrefix + s.id);
        Credits = 5000;
        PlayerPrefs.SetInt(PrefKey, Credits);
        Debug.Log("[Nitches] Credit save reset.");
    }
}
