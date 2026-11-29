using UnityEngine;
using UnityEngine.EventSystems;
using UnityEngine.UI;
using System.Collections.Generic;

/// <summary>
/// Car selection (garage prototype) shown before gameplay. Lists all
/// cars from CarCatalog with name, price and ownership state.
/// Tap a card to choose it, tap a locked card to buy it (if you have
/// enough CR), then press PLAY to drive that car.
/// Uses generated UI only - no sprite/font assets required.
/// </summary>
public class CarSelector : MonoBehaviour
{
    private const float RefWidth = 1280f;
    private const float RefHeight = 720f;

    private static readonly Color PanelBg = new Color(0.05f, 0.06f, 0.08f, 0.94f);
    private static readonly Color CardOwned = new Color(0.10f, 0.14f, 0.18f, 0.96f);
    private static readonly Color CardLocked = new Color(0.08f, 0.07f, 0.08f, 0.92f);
    private static readonly Color CardSelected = new Color(0.20f, 0.28f, 0.38f, 0.98f);
    private static readonly Color TextWhite = Color.white;
    private static readonly Color TextDim = new Color(1f, 1f, 1f, 0.55f);
    private static readonly Color Accent = new Color(1f, 0.82f, 0.35f);
    private static readonly Color Green = new Color(0.4f, 0.9f, 0.55f, 1f);
    private static readonly Color Red = new Color(0.95f, 0.45f, 0.45f, 1f);

    private Canvas _canvas;
    private RectTransform _panel;
    private RectTransform _content;
    private Text _creditsText;
    private Button _playBtn;
    private CarCatalog.Spec _chosen;

    private readonly List<GameObject> _cards = new();

    public void Show(System.Action<CarCatalog.Spec> onChosen)
    {
        _onChosen = onChosen;
        Build();
        gameObject.SetActive(true);
    }

    public void Hide() => gameObject.SetActive(false);

    private System.Action<CarCatalog.Spec> _onChosen;

    private void Awake() => gameObject.SetActive(false);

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
        bi.color = new Color(0f, 0f, 0f, 0.6f);
        bi.raycastTarget = true;

        // panel
        var panelGo = new GameObject("Panel");
        panelGo.transform.SetParent(_canvas.transform, false);
        _panel = panelGo.AddComponent<RectTransform>();
        _panel.anchorMin = _panel.anchorMax = new Vector2(0.5f, 0.5f);
        _panel.pivot = new Vector2(0.5f, 0.5f);
        _panel.sizeDelta = new Vector2(1120f, 640f);
        var pi = panelGo.AddComponent<Image>();
        pi.color = PanelBg;
        pi.raycastTarget = true;

        // header: credits
        var headerGo = new GameObject("Header");
        headerGo.transform.SetParent(_panel, false);
        var hrt = headerGo.AddComponent<RectTransform>();
        hrt.anchorMin = new Vector2(0f, 1f);
        hrt.anchorMax = new Vector2(1f, 1f);
        hrt.offsetMin = new Vector2(30f, -28f);
        hrt.offsetMax = new Vector2(-30f, -10f);
        var htxt = new GameObject("CreditsText").AddComponent<Text>();
        htxt.transform.SetParent(hrt, false);
        htxt.font = BuiltinFont();
        htxt.fontSize = 24;
        htxt.alignment = TextAnchor.MiddleLeft;
        htxt.color = Accent;
        var htrt = htxt.GetComponent<RectTransform>();
        htrt.anchorMin = htrt.anchorMax = new Vector2(0f, 0.5f);
        htrt.pivot = new Vector2(0f, 0.5f);
        htrt.sizeDelta = new Vector2(300f, 32f);
        _creditsText = htxt;

        // scroll list
        var listGo = new GameObject("List");
        listGo.transform.SetParent(_panel, false);
        _content = listGo.AddComponent<RectTransform>();
        _content.anchorMin = new Vector2(0f, 0f);
        _content.anchorMax = new Vector2(1f, 1f);
        _content.offsetMin = new Vector2(30f, 90f);
        _content.offsetMax = new Vector2(-30f, 90f);

        var scroll = listGo.AddComponent<ScrollRect>();
        scroll.horizontal = false;
        scroll.vertical = true;
        scroll.movementType = ScrollRect.MovementType.Elastic;
        scroll.decelerationRate = 0.05f;
        scroll.elasticity = 0.1f;

        var viewport = new GameObject("Viewport");
        viewport.transform.SetParent(_content, false);
        var vrt = viewport.AddComponent<RectTransform>();
        vrt.anchorMin = vrt.anchorMax = Vector2.zero;
        vrt.sizeDelta = Vector2.zero;
        viewport.AddComponent<Mask>().showMaskGraphic = false;

        _content = new GameObject("Content");
        _content.transform.SetParent(vrt, false);
        var crt = _content.AddComponent<RectTransform>();
        crt.anchorMin = new Vector2(0f, 1f);
        crt.anchorMax = new Vector2(0f, 1f);
        crt.pivot = new Vector2(0f, 1f);
        crt.sizeDelta = new Vector2(_content.sizeDelta.x, 0f);
        var cg = _content.AddComponent<ContentSizeFitter>();
        cg.verticalFit = ContentSizeFitter.FitMode.PreferredSize;
        var cl = _content.AddComponent<VerticalLayoutGroup>();
        cl.spacing = 14f;
        cl.padding = new RectOffset(0, 0, 10, 10);
        cl.childAlignment = TextAnchor.MiddleLeft;
        scroll.content = crt;

        float y = 0f;
        foreach (var spec in CarCatalog.All)
        {
            var card = MakeCard(spec, crt, ref y);
            _cards.Add(card);
        }

        // PLAY button (bottom)
        var playGo = new GameObject("BtnPlay");
        playGo.transform.SetParent(_panel, false);
        var playRt = playGo.AddComponent<RectTransform>();
        playRt.anchorMin = playRt.anchorMax = new Vector2(0.5f, 0f);
        playRt.pivot = new Vector2(0.5f, 0f);
        playRt.sizeDelta = new Vector2(360f, 72f);
        playRt.anchoredPosition = new Vector2(0f, 24f);
        _playBtn = playGo.AddComponent<Button>();
        var playImg = playGo.AddComponent<Image>();
        playImg.color = Accent;
        var playTxt = new GameObject("Label").AddComponent<Text>();
        playTxt.transform.SetParent(playRt, false);
        playTxt.font = BuiltinFont();
        playTxt.text = "PLAY";
        playTxt.fontSize = 32;
        playTxt.alignment = TextAnchor.MiddleCenter;
        playTxt.color = Color.black;
        var playLabRt = playTxt.GetComponent<RectTransform>();
        playLabRt.anchorMin = playLabRt.anchorMax = Vector2.one * 0.5f;
        playLabRt.sizeDelta = playRt.sizeDelta;
        var playTrig = playGo.AddComponent<EventTrigger>();
        var playDown = new EventTrigger.Entry { eventID = EventTriggerType.PointerDown };
        playDown.callback.AddListener(_ => playImg.color = new Color(0.9f, 0.7f, 0.2f, 1f));
        playTrig.triggers.Add(playDown);
        var playUp = new EventTrigger.Entry { eventID = EventTriggerType.PointerUp };
        playUp.callback.AddListener(_ =>
        {
            playImg.color = Accent;
            if (_chosen != null && CreditSystem.Instance.Owns(_chosen.id))
            {
                Hide();
                _onChosen?.Invoke(_chosen);
            }
        });
        playTrig.triggers.Add(playUp);

        Refresh();
    }

    private GameObject MakeCard(CarCatalog.Spec spec, Transform parent, ref float y)
    {
        var cardGo = new GameObject("Card_" + spec.id);
        cardGo.transform.SetParent(parent, false);
        var crt = cardGo.AddComponent<RectTransform>();
        crt.anchorMin = new Vector2(0f, 1f);
        crt.anchorMax = new Vector2(0f, 1f);
        crt.pivot = new Vector2(0f, 1f);
        crt.sizeDelta = new Vector2(parent.GetComponent<RectTransform>().sizeDelta.x - 20f, 100f);
        crt.anchoredPosition = new Vector2(10f, -y);

        var img = cardGo.AddComponent<Image>();
        img.color = CardLocked;
        img.raycastTarget = true;

        // name
        var nameTxt = new GameObject("Name").AddComponent<Text>();
        nameTxt.transform.SetParent(crt, false);
        nameTxt.font = BuiltinFont();
        nameTxt.fontSize = 22;
        nameTxt.alignment = TextAnchor.MiddleLeft;
        nameTxt.color = TextWhite;
        var nrt = nameTxt.GetComponent<RectTransform>();
        nrt.anchorMin = new Vector2(0f, 0.55f);
        nrt.anchorMax = new Vector2(0f, 0.55f);
        nrt.pivot = new Vector2(0f, 0.5f);
        nrt.sizeDelta = new Vector2(520f, 30f);
        nrt.anchoredPosition = new Vector2(18f, 14f);

        // price / status
        var subTxt = new GameObject("Sub").AddComponent<Text>();
        subTxt.transform.SetParent(crt, false);
        subTxt.font = BuiltinFont();
        subTxt.fontSize = 18;
        subTxt.alignment = TextAnchor.MiddleLeft;
        subTxt.color = Accent;
        var srt = subTxt.GetComponent<RectTransform>();
        srt.anchorMin = new Vector2(0f, 0.55f);
        srt.anchorMax = new Vector2(0f, 0.55f);
        srt.pivot = new Vector2(0f, 0.5f);
        srt.sizeDelta = new Vector2(240f, 26f);
        srt.anchoredPosition = new Vector2(18f, -14f);

        // buy/select trigger
        var trig = cardGo.AddComponent<EventTrigger>();
        var enter = new EventTrigger.Entry { eventID = EventTriggerType.PointerEnter };
        enter.callback.AddListener(_ =>
        {
            bool owned = CreditSystem.Instance.Owns(spec.id);
            img.color = (_chosen == spec && owned) ? CardSelected :
                        (owned ? new Color(0.14f, 0.18f, 0.24f, 0.98f) : CardLocked);
        });
        trig.triggers.Add(enter);
        var exit = new EventTrigger.Entry { eventID = EventTriggerType.PointerExit };
        exit.callback.AddListener(_ => Refresh());
        trig.triggers.Add(exit);
        var click = new EventTrigger.Entry { eventID = EventTriggerType.PointerClick };
        click.callback.AddListener(_ =>
        {
            var cs = CreditSystem.Instance;
            if (cs.Owns(spec.id))
            {
                _chosen = spec;
                Refresh();
                return;
            }
            // try to buy
            if (cs.Buy(spec.id, spec.priceCr))
            {
                _chosen = spec;
                Refresh();
            }
            else
            {
                // not enough money - flash red
                img.color = Red;
                // would normally show a toast here
            }
        });
        trig.triggers.Add(click);

        y += 114f;
        return cardGo;
    }

    private void Refresh()
    {
        var cs = CreditSystem.Instance;
        _creditsText.text = "CREDITS: " + cs.Credits.ToString() + " CR";

        foreach (var card in _cards)
        {
            var img = card.GetComponent<Image>();
            var specId = card.name.Replace("Card_", "");
            var spec = CarCatalog.Get(specId);
            if (spec == null) continue;

            bool owned = cs.Owns(spec.id);
            bool selected = _chosen == spec;

            // update name/status text
            var nameTxt = card.transform.Find("Name").GetComponent<Text>();
            var subTxt = card.transform.Find("Sub").GetComponent<Text>();
            nameTxt.text = spec.displayName;
            subTxt.text = owned
                ? (selected ? "SELECTED" : "OWNED")
                : (spec.priceCr > 0 ? spec.priceCr.ToString() + " CR" : "START");

            img.color = selected && owned ? CardSelected : (owned ? CardOwned : CardLocked);
        }

        bool canPlay = _chosen != null && cs.Owns(_chosen.id);
        _playBtn.interactable = canPlay;
        var playImg = _playBtn.GetComponent<Image>();
        playImg.color = canPlay ? Accent : new Color(0.35f, 0.35f, 0.4f, 0.7f);
    }

    private Font BuiltinFont()
    {
        var f = Resources.GetBuiltinResource<Font>("LegacyRuntime.ttf");
        if (f == null) f = Resources.GetBuiltinResource<Font>("Arial.ttf");
        return f;
    }
}
