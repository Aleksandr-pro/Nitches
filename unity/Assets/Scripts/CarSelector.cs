using UnityEngine;
using UnityEngine.EventSystems;
using UnityEngine.UI;
using System.Collections.Generic;

/// <summary>
/// Car selection (garage prototype) shown before gameplay. Lists all
/// unlocked cars from CarCatalog with name, price and availability.
/// Tap a card to choose, then press PLAY to drive that car.
/// Uses generated UI only - no sprite/font assets required.
/// </summary>
public class CarSelector : MonoBehaviour
{
    private const float RefWidth = 1280f;
    private const float RefHeight = 720f;

    private static readonly Color PanelBg = new Color(0.05f, 0.06f, 0.08f, 0.92f);
    private static readonly Color CardBg = new Color(0.10f, 0.12f, 0.16f, 0.95f);
    private static readonly Color CardSelected = new Color(0.18f, 0.24f, 0.32f, 0.98f);
    private static readonly Color CardLocked = new Color(0.08f, 0.08f, 0.10f, 0.9f);
    private static readonly Color TextWhite = Color.white;
    private static readonly Color TextDim = new Color(1f, 1f, 1f, 0.6f);
    private static readonly Color Accent = new Color(1f, 0.82f, 0.35f);
    private static readonly Color LockedTint = new Color(0.5f, 0.5f, 0.55f, 0.5f);

    private Canvas _canvas;
    private RectTransform _panel;
    private RectTransform _list;
    private Text _title;
    private Text _hint;
    private Button _playBtn;
    private CarCatalog.Spec _chosen;

    private readonly List<GameObject> _cards = new();

    public void Show(System.Action<CarCatalog.Spec> onChosen)
    {
        _onChosen = onChosen;
        Build();
        gameObject.SetActive(true);
    }

    public void Hide()
    {
        gameObject.SetActive(false);
    }

    private System.Action<CarCatalog.Spec> _onChosen;

    private void Awake()
    {
        gameObject.SetActive(false);
    }

    private void Build()
    {
        if (_canvas != null) return;

        var go = new GameObject("CarSelectorCanvas");
        go.transform.SetParent(transform, false);
        _canvas = go.AddComponent<Canvas>();
        _canvas.renderMode = RenderMode.ScreenSpaceOverlay;
        go.AddComponent<CanvasScaler>();
        go.AddComponent<GraphicRaycaster>();

        // backdrop
        var back = new GameObject("Backdrop");
        back.transform.SetParent(_canvas.transform, false);
        var brt = back.AddComponent<RectTransform>();
        brt.anchorMin = brt.anchorMax = Vector2.zero;
        brt.sizeDelta = new Vector2(RefWidth, RefHeight);
        var bi = back.AddComponent<Image>();
        bi.color = new Color(0f, 0f, 0f, 0.55f);
        bi.raycastTarget = true;

        // panel
        var panelGo = new GameObject("Panel");
        panelGo.transform.SetParent(_canvas.transform, false);
        _panel = panelGo.AddComponent<RectTransform>();
        _panel.anchorMin = new Vector2(0.5f, 0.5f);
        _panel.anchorMax = new Vector2(0.5f, 0.5f);
        _panel.pivot = new Vector2(0.5f, 0.5f);
        _panel.sizeDelta = new Vector2(1100f, 620f);
        var pi = panelGo.AddComponent<Image>();
        pi.color = PanelBg;
        pi.raycastTarget = true;

        // title
        var titleGo = new GameObject("Title");
        titleGo.transform.SetParent(_panel, false);
        _title = MakeText(titleGo.transform, "GARAGE - CHOOSE CAR", 30, TextAnchor.MiddleCenter,
            new Vector2(0.5f, 1f), new Vector2(1000f, 44f), new Vector2(0f, -30f), TextWhite);

        // scroll list
        var listGo = new GameObject("List");
        listGo.transform.SetParent(_panel, false);
        _list = listGo.AddComponent<RectTransform>();
        _list.anchorMin = new Vector2(0f, 0f);
        _list.anchorMax = new Vector2(1f, 1f);
        _list.offsetMin = new Vector2(40f, 110f);
        _list.offsetMax = new Vector2(-40f, -80f);

        var scroll = listGo.AddComponent<ScrollRect>();
        scroll.horizontal = false;
        scroll.vertical = true;
        scroll.movementType = ScrollRect.MovementType.Elastic;
        scroll.decelerationRate = 0.05f;
        scroll.elasticity = 0.1f;

        var viewport = new GameObject("Viewport");
        viewport.transform.SetParent(_list, false);
        var vrt = viewport.AddComponent<RectTransform>();
        vrt.anchorMin = vrt.anchorMax = Vector2.zero;
        vrt.sizeDelta = Vector2.zero;
        viewport.AddComponent<Mask>().showMaskGraphic = false;

        var content = new GameObject("Content");
        content.transform.SetParent(vrt, false);
        var crt = content.AddComponent<RectTransform>();
        crt.anchorMin = new Vector2(0f, 1f);
        crt.anchorMax = new Vector2(0f, 1f);
        crt.pivot = new Vector2(0f, 1f);
        crt.sizeDelta = new Vector2(_list.sizeDelta.x, 0f);
        var cg = content.AddComponent<ContentSizeFitter>();
        cg.verticalFit = ContentSizeFitter.FitMode.PreferredSize;
        var cl = content.AddComponent<VerticalLayoutGroup>();
        cl.spacing = 12f;
        cl.padding = new RectOffset(0, 0, 10, 10);
        cl.childAlignment = TextAnchor.MiddleLeft;
        scroll.content = crt;

        float y = 0f;
        int index = 0;
        foreach (var spec in CarCatalog.All)
        {
            var card = MakeCard(spec, index, crt, ref y);
            _cards.Add(card);
            index++;
        }

        // PLAY button
        var playGo = new GameObject("BtnPlay");
        playGo.transform.SetParent(_panel, false);
        var playRt = playGo.AddComponent<RectTransform>();
        playRt.anchorMin = playRt.anchorMax = new Vector2(0.5f, 0f);
        playRt.pivot = new Vector2(0.5f, 0f);
        playRt.sizeDelta = new Vector2(340f, 70f);
        playRt.anchoredPosition = new Vector2(0f, 24f);
        _playBtn = playGo.AddComponent<Button>();
        var playImg = playGo.AddComponent<Image>();
        playImg.color = Accent;
        var playTxt = new GameObject("Label").AddComponent<Text>();
        playTxt.transform.SetParent(playRt, false);
        playTxt.font = BuiltinFont();
        playTxt.text = "PLAY";
        playTxt.fontSize = 30;
        playTxt.alignment = TextAnchor.MiddleCenter;
        playTxt.color = Color.black;
        var playLabRt = playTxt.GetComponent<RectTransform>();
        playLabRt.anchorMin = playLabRt.anchorMax = Vector2.one * 0.5f;
        playLabRt.sizeDelta = playRt.sizeDelta;
        var playTrig = playGo.AddComponent<EventTrigger>();
        var playDown = new EventTrigger.Entry { eventID = EventTriggerType.PointerDown };
        playDown.callback.AddListener(_ => { _playBtn.image.color = new Color(0.9f, 0.7f, 0.2f, 1f); });
        playTrig.triggers.Add(playDown);
        var playUp = new EventTrigger.Entry { eventID = EventTriggerType.PointerUp };
        playUp.callback.AddListener(_ =>
        {
            _playBtn.image.color = Accent;
            if (_chosen != null && _chosen.available)
            {
                Hide();
                _onChosen?.Invoke(_chosen);
            }
        });
        playTrig.triggers.Add(playUp);

        // hint
        var hintGo = new GameObject("Hint");
        hintGo.transform.SetParent(_panel, false);
        _hint = MakeText(hintGo.transform, "", 16, TextAnchor.LowerCenter,
            new Vector2(0.5f, 0f), new Vector2(1000f, 30f), new Vector2(0f, 10f), TextDim);

        UpdateSelection();
    }

    private GameObject MakeCard(CarCatalog.Spec spec, int index, Transform parent, ref float y)
    {
        var cardGo = new GameObject("Card_" + spec.id);
        cardGo.transform.SetParent(parent, false);
        var crt = cardGo.AddComponent<RectTransform>();
        crt.anchorMin = new Vector2(0f, 1f);
        crt.anchorMax = new Vector2(0f, 1f);
        crt.pivot = new Vector2(0f, 1f);
        crt.sizeDelta = new Vector2(_list.sizeDelta.x - 20f, 96f);
        crt.anchoredPosition = new Vector2(10f, -y);

        var img = cardGo.AddComponent<Image>();
        img.color = spec.available ? CardBg : CardLocked;
        img.raycastTarget = true;

        // name
        var nameTxt = new GameObject("Name").AddComponent<Text>();
        nameTxt.transform.SetParent(crt, false);
        nameTxt.font = BuiltinFont();
        nameTxt.text = spec.displayName + (spec.available ? "" : "  (pending sync)");
        nameTxt.fontSize = 22;
        nameTxt.alignment = TextAnchor.MiddleLeft;
        nameTxt.color = spec.available ? TextWhite : TextDim;
        var nrt = nameTxt.GetComponent<RectTransform>();
        nrt.anchorMin = new Vector2(0f, 0.5f);
        nrt.anchorMax = new Vector2(0f, 0.5f);
        nrt.pivot = new Vector2(0f, 0.5f);
        nrt.sizeDelta = new Vector2(460f, 32f);
        nrt.anchoredPosition = new Vector2(16f, 10f);

        // price / id
        var subTxt = new GameObject("Sub").AddComponent<Text>();
        subTxt.transform.SetParent(crt, false);
        subTxt.font = BuiltinFont();
        subTxt.text = spec.priceCr > 0 ? (spec.priceCr.ToString() + " CR") : "START CAR";
        subTxt.fontSize = 16;
        subTxt.alignment = TextAnchor.MiddleLeft;
        subTxt.color = Accent;
        var srt = subTxt.GetComponent<RectTransform>();
        srt.anchorMin = new Vector2(0f, 0.5f);
        srt.anchorMax = new Vector2(0f, 0.5f);
        srt.pivot = new Vector2(0f, 0.5f);
        srt.sizeDelta = new Vector2(220f, 24f);
        srt.anchoredPosition = new Vector2(16f, -20f);

        // select trigger
        var trig = cardGo.AddComponent<EventTrigger>();
        var enter = new EventTrigger.Entry { eventID = EventTriggerType.PointerEnter };
        enter.callback.AddListener(_ => { if (_chosen == spec) img.color = CardSelected; else img.color = new Color(0.14f, 0.16f, 0.22f, 0.98f); });
        trig.triggers.Add(enter);
        var exit = new EventTrigger.Entry { eventID = EventTriggerType.PointerExit };
        exit.callback.AddListener(_ => UpdateSelection());
        trig.triggers.Add(exit);
        var click = new EventTrigger.Entry { eventID = EventTriggerType.PointerClick };
        click.callback.AddListener(_ =>
        {
            if (!spec.available) return;
            _chosen = spec;
            UpdateSelection();
            _hint.text = spec.available ? ("Selected: " + spec.displayName) : "";
        });
        trig.triggers.Add(click);

        y += 108f;
        return cardGo;
    }

    private void UpdateSelection()
    {
        foreach (var card in _cards)
        {
            var img = card.GetComponent<Image>();
            var specId = card.name.Replace("Card_", "");
            var spec = CarCatalog.Get(specId);
            if (spec == null) continue;
            bool isSelected = _chosen == spec;
            bool avail = spec.available;
            img.color = isSelected && avail ? CardSelected : (avail ? CardBg : CardLocked);
        }
        _playBtn.interactable = _chosen != null && _chosen.available;
        var playImg = _playBtn.GetComponent<Image>();
        playImg.color = (_chosen != null && _chosen.available) ? Accent : new Color(0.4f, 0.4f, 0.45f, 0.7f);
        _hint.text = _chosen != null
            ? (_chosen.available ? ("Selected: " + _chosen.displayName) : "Car not available - run sync first")
            : "Select a car, then PLAY";
    }

    private Text MakeText(Transform parent, string text, int size, TextAnchor anchor,
                          Vector2 anchorMinMax, Vector2 dim, Vector2 anchored, Color color)
    {
        var go = new GameObject("Text");
        go.transform.SetParent(parent, false);
        var t = go.AddComponent<Text>();
        t.font = BuiltinFont();
        t.text = text;
        t.fontSize = size;
        t.alignment = anchor;
        t.color = color;
        var rt = go.GetComponent<RectTransform>();
        rt.anchorMin = rt.anchorMax = anchorMinMax;
        rt.pivot = anchorMinMax;
        rt.sizeDelta = dim;
        rt.anchoredPosition = anchored;
        return t;
    }

    private Font BuiltinFont()
    {
        var f = Resources.GetBuiltinResource<Font>("LegacyRuntime.ttf");
        if (f == null) f = Resources.GetBuiltinResource<Font>("Arial.ttf");
        return f;
    }
}
