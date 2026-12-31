package com.zaochih.gateline.probe;

import android.app.Activity;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.net.Uri;
import android.media.AudioManager;
import android.media.ToneGenerator;
import android.nfc.NfcAdapter;
import android.nfc.Tag;
import android.nfc.tech.IsoDep;
import android.nfc.tech.NfcF;
import android.os.Build;
import android.os.Bundle;
import android.view.View;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneId;
import java.time.temporal.ChronoUnit;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;
import java.util.TreeSet;

/**
 * 只读：SELECT、READ BINARY、READ RECORD、GET RESPONSE、查余额，FeliCa 只用 Polling、查服务与免加密读，不发任何写卡或认证指令。
 * 可以一张接一张地读，每张各存一个文件，分享时合成一个，可以只分享上次之后读的。
 * 存下的 JSON 与过闸的导出格式相同，键名见 TransitKit 的 CardReader.probe。
 */
public final class MainActivity extends Activity implements NfcAdapter.ReaderCallback {
    /** 名称、AID、循环记录文件、显示名 */
    private static final Object[][] APPLICATIONS = {
        {"tUnion", "A000000632010105", new int[] {0x1E, 0x18}, "交通联合"},
        {"cityUnion", "A00000000386980701", new int[] {0x18, 0x10, 0x06, 0x1A}, "城市一卡通"},
        {"shenzhen", "5041592E535A54", new int[] {0x18}, "深圳通"},
        {"wuhan", "4150312E5748435443", new int[] {0x18}, "武汉通"},
        {"tianfu", "D156000015B9ABB9B2D3A6D3C3", new int[] {0x18, 0x10, 0x09}, "天府通"},
        {"lingnan", "5041592E5449434C", new int[] {0x18}, "岭南通"},
    };
    /** 岭南通的卡号与有效期在另一个应用里 */
    private static final String LINGNAN_INFO = "5041592E41505059";

    static final String EXTENSION = ".gateline";
    /** 分享到哪个时间为止的文件 */
    private static final String SHARED_UNTIL = "sharedUntil";

    private NfcAdapter adapter;
    private TextView text;
    private Button shareNew;
    private Button shareAll;
    private final ToneGenerator tone = new ToneGenerator(AudioManager.STREAM_NOTIFICATION, 80);
    /** 这次打开后读过的卡，同一张只留最后一次 */
    private final Map<String, String> done = new LinkedHashMap<>();

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        text = new TextView(this);
        text.setTextSize(16);
        text.setTextIsSelectable(true);
        int padding = Math.round(24 * getResources().getDisplayMetrics().density);
        text.setPadding(padding, padding, padding, padding);
        shareNew = new Button(this);
        shareNew.setText("分享新增");
        shareNew.setOnClickListener(view -> share(unshared()));
        shareAll = new Button(this);
        shareAll.setText("分享全部");
        shareAll.setOnClickListener(view -> share(saved()));
        LinearLayout stack = new LinearLayout(this);
        stack.setOrientation(LinearLayout.VERTICAL);
        for (Button button : new Button[] {shareNew, shareAll}) {
            stack.addView(button, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT));
        }
        stack.addView(text);
        ScrollView scroll = new ScrollView(this);
        scroll.setFitsSystemWindows(true);
        scroll.addView(stack);
        setContentView(scroll);
        adoptLastShare();
        adapter = NfcAdapter.getDefaultAdapter(this);
        show(adapter != null && adapter.isEnabled() ? "贴卡" : "请打开 NFC");
    }

    @Override
    protected void onResume() {
        super.onResume();
        updateButtons(); // 从分享界面回来
        if (adapter == null) return;
        Bundle options = new Bundle();
        options.putInt(NfcAdapter.EXTRA_READER_PRESENCE_CHECK_DELAY, 5000);
        adapter.enableReaderMode(this, this,
            NfcAdapter.FLAG_READER_NFC_A | NfcAdapter.FLAG_READER_NFC_B | NfcAdapter.FLAG_READER_NFC_F | NfcAdapter.FLAG_READER_SKIP_NDEF_CHECK, options);
    }

    @Override
    protected void onPause() {
        super.onPause();
        if (adapter != null) adapter.disableReaderMode(this);
    }

    @Override
    public void onTagDiscovered(Tag tag) {
        IsoDep card = IsoDep.get(tag);
        NfcF feliCa = NfcF.get(tag);
        if (card == null && feliCa != null) {
            readFeliCa(tag, feliCa);
            return;
        }
        if (card == null) {
            finish("不支持的卡", false);
            return;
        }
        show("正在读取，请勿移动");
        JSONArray wallets = new JSONArray();
        String failure = null;
        try {
            card.connect();
            card.setTimeout(5000);
            // 先把各钱包的余额与记录读完，再逐个文件读
            // 岭南通要最先选：有的卡选过别的应用，就选不中它了。存的时候仍放在最后
            JSONObject lingnan = readWallet(card, APPLICATIONS[APPLICATIONS.length - 1]);
            for (int i = 0; i < APPLICATIONS.length - 1; i++) {
                JSONObject wallet = readWallet(card, APPLICATIONS[i]);
                if (wallet != null) wallets.put(wallet);
            }
            if (lingnan != null) wallets.put(lingnan);
            for (int i = 0; i < wallets.length(); i++) probe(card, wallets.getJSONObject(i));
        } catch (IOException | JSONException | RuntimeException error) {
            failure = error.getClass().getSimpleName();
        } finally {
            try { card.close(); } catch (IOException ignored) { }
        }
        if (wallets.length() == 0) {
            finish(failure == null ? "没有认得的钱包" : "中断，请重新贴卡", false);
            return;
        }
        try {
            // 中断时也存下已读到的
            save(new JSONObject().put("uid", hex(tag.getId())).put("wallets", wallets));
            String key = identity(wallets, tag);
            // 不完整的不盖掉先前读完的
            if (failure == null || !done.containsKey(key)) done.put(key, summary(wallets) + (failure == null ? "" : "  不完整"));
            finish(failure == null ? "已读完，可以换下一张" : "中途断开，请重新贴这张", failure == null);
        } catch (IOException | JSONException error) {
            finish("没存下来：" + error.getMessage(), false);
        }
    }

    // FeliCa。字段与 TransitKit 的 FeliCaReader 相同

    private void readFeliCa(Tag tag, NfcF card) {
        show("正在读取，请勿移动");
        try {
            card.connect();
            card.setTimeout(2000);
            byte[] octopus = poll(card, 0x8008);
            byte[] japan = octopus == null ? poll(card, 0x0003) : null;
            if (octopus == null && japan == null) {
                finish("不支持的 FeliCa 卡 " + hex(card.getSystemCode()), false);
                return;
            }
            byte[] id = octopus != null ? octopus : japan;
            byte[] block = readBlock(card, id, octopus != null ? 0x0117 : 0x008B, 0);
            if (block == null) {
                finish("读不到余额", false);
                return;
            }
            JSONArray entries = new JSONArray();
            JSONArray raw = new JSONArray().put(hex(block));
            int balance;
            if (octopus != null) {
                // 单位一毫，2017 年 10 月起固定偏移是 500，见 Metrodroid 的 Octopus 说明
                balance = ((block[0] & 0xFF) << 24 | (block[1] & 0xFF) << 16 | (block[2] & 0xFF) << 8 | block[3] & 0xFF) - 500;
                balance *= 10;
            } else {
                balance = (block[11] & 0xFF) | (block[12] & 0xFF) << 8;
                for (int number = 0; number < 20; number++) {
                    byte[] row = readBlock(card, id, 0x090F, number);
                    if (row == null) break;
                    raw.put(hex(row));
                    JSONObject entry = entry(row);
                    if (entry != null) entries.put(entry);
                }
            }
            String name = octopus != null ? "八达通" : "日本交通 IC 卡";
            // raw 与 services 是过闸不认的键，导入时忽略，留着核对
            JSONObject services = new JSONObject();
            String found = octopus != null ? readServices(card, id, services) : "";
            save(new JSONObject().put("wallets", new JSONArray()).put("feliCa", new JSONObject()
                .put("name", name).put("number", hex(id)).put("balance", balance)
                .put("currency", octopus != null ? "HKD" : "JPY").put("entries", entries).put("raw", raw).put("services", services)));
            done.put(hex(id), name + "  " + (octopus != null ? String.format(Locale.ROOT, "HK$%.2f", balance / 100.0) : "¥" + balance)
                + (entries.length() > 0 ? "  " + entries.length() + " 条" : "") + found);
            finish("已读完，可以换下一张", true);
        } catch (IOException | JSONException | RuntimeException error) {
            finish("中断，请重新贴卡", false);
        } finally {
            try { card.close(); } catch (IOException ignored) { }
        }
    }

    /**
     * 把卡上不用密钥就能读的服务全部读出来；要密钥的只记下代码，不去认证。中途断开时留下已读到的。
     * 键是服务代码，值是各块原文；keyed 是要密钥的服务。
     */
    private static String readServices(NfcF card, byte[] id, JSONObject services) throws JSONException {
        JSONArray keyed = new JSONArray();
        int open = 0;
        String note = "";
        try {
            TreeSet<Integer> codes = searchServices(card, id);
            services.put("method", codes.isEmpty() ? "request" : "search");
            if (codes.isEmpty()) codes = requestServices(card, id);
            for (int code : codes) {
                String name = String.format(Locale.ROOT, "%04X", code);
                if ((code & 1) == 0) {
                    keyed.put(name);
                    continue;
                }
                JSONArray blocks = new JSONArray();
                services.put(name, blocks);
                open++;
                for (int number = 0; number < 64; number++) {
                    byte[] block = readBlock(card, id, code, number);
                    if (block == null) break;
                    blocks.put(hex(block));
                }
            }
        } catch (IOException lost) {
            services.put("lost", true);
            note = "  不完整";
        }
        services.put("keyed", keyed);
        return "  可读 " + open + " 项，加密 " + keyed.length() + " 项" + note;
    }

    /** 逐个问卡有哪些服务。有的卡不应答，返回空。 */
    private static TreeSet<Integer> searchServices(NfcF card, byte[] id) {
        TreeSet<Integer> codes = new TreeSet<>();
        try {
            for (int index = 0; index < 512; index++) {
                byte[] command = new byte[12];
                command[0] = 12;
                command[1] = 0x0A;
                System.arraycopy(id, 0, command, 2, 8);
                command[10] = (byte) index;
                command[11] = (byte) (index >> 8);
                byte[] response = card.transceive(command);
                if (response.length < 12 || response[1] != 0x0B) break;
                int code = (response[10] & 0xFF) | (response[11] & 0xFF) << 8;
                if (code == 0xFFFF) break;
                // 四字节的是区域，不是服务
                if (response.length == 12) codes.add(code);
            }
        } catch (IOException silent) {
            // 不支持这条指令的卡不应答；已问到的照用
        }
        return codes;
    }

    /** 卡不肯列服务时，把可能的代码问一遍：1024 个编号，各种读写方式。 */
    private static TreeSet<Integer> requestServices(NfcF card, byte[] id) throws IOException {
        TreeSet<Integer> codes = new TreeSet<>();
        int[] all = new int[1024 * 16];
        for (int i = 0; i < all.length; i++) all[i] = (i / 16) << 6 | (0x08 + i % 16);
        for (int start = 0; start < all.length; start += 32) {
            byte[] command = new byte[11 + 64];
            command[0] = (byte) command.length;
            command[1] = 0x02;
            System.arraycopy(id, 0, command, 2, 8);
            command[10] = 32;
            for (int i = 0; i < 32; i++) {
                command[11 + i * 2] = (byte) all[start + i];
                command[12 + i * 2] = (byte) (all[start + i] >> 8);
            }
            byte[] response = card.transceive(command);
            if (response.length < 11 + 64 || response[1] != 0x03) break;
            for (int i = 0; i < 32; i++) {
                if (response[11 + i * 2] != (byte) 0xFF || response[12 + i * 2] != (byte) 0xFF) codes.add(all[start + i]);
            }
        }
        return codes;
    }

    /** 按系统代码找卡，返回 8 字节 IDm；没有应答就是没有这个系统。 */
    private static byte[] poll(NfcF card, int system) {
        try {
            byte[] response = card.transceive(new byte[] {6, 0x00, (byte) (system >> 8), (byte) system, 0x01, 0x00});
            return response.length >= 10 && response[1] == 0x01 ? Arrays.copyOfRange(response, 2, 10) : null;
        } catch (IOException none) {
            return null;
        }
    }

    /** 免加密读一块，卡拒绝时为空。服务代码按小端写。 */
    private static byte[] readBlock(NfcF card, byte[] id, int service, int number) throws IOException {
        byte[] command = new byte[16];
        command[0] = 16;
        command[1] = 0x06;
        System.arraycopy(id, 0, command, 2, 8);
        command[10] = 1;
        command[11] = (byte) service;
        command[12] = (byte) (service >> 8);
        command[13] = 1;
        command[14] = (byte) 0x80;
        command[15] = (byte) number;
        byte[] response = card.transceive(command);
        return response.length >= 29 && response[1] == 0x07 && response[10] == 0 && response[11] == 0 ? Arrays.copyOfRange(response, 13, 29) : null;
    }

    /** 日期为零的是空位。 */
    private static JSONObject entry(byte[] row) throws JSONException {
        int day = (row[4] & 0xFF) << 8 | row[5] & 0xFF;
        if (day == 0) return null;
        JSONObject entry = new JSONObject().put("balance", (row[10] & 0xFF) | (row[11] & 0xFF) << 8)
            .put("isTopUp", Arrays.asList(0x02, 0x07, 0x14, 0x15, 0x17, 0x1F, 0x48, 0x49).contains(row[1] & 0x7F));
        int kind = row[0] & 0xFF, time = kind == 0xC7 || kind == 0xC8 ? (row[6] & 0xFF) << 8 | row[7] & 0xFF : 0;
        try {
            Instant date = LocalDate.of(2000 + (day >> 9), day >> 5 & 0x0F, day & 0x1F).atTime(time >> 11, time >> 5 & 0x3F)
                .atZone(ZoneId.of("Asia/Tokyo")).toInstant();
            entry.put("date", date.toString());
        } catch (java.time.DateTimeException ignored) { }
        return entry;
    }

    // 读卡

    private static JSONObject readWallet(IsoDep card, Object[] application) throws IOException, JSONException {
        boolean isTUnion = application[0].equals("tUnion"), isLingnan = application[0].equals("lingnan");
        JSONObject wallet = new JSONObject();
        JSONObject files = new JSONObject();
        if (isLingnan && select(card, LINGNAN_INFO).isSuccess()) {
            Response info = transmit(card, new byte[] {0x00, (byte) 0xB0, (byte) 0x95, 0x00, 0x00});
            if (info.isSuccess() && info.data.length > 0) files.put("15", hex(info.data));
            Response extra = readRecord(card, 1, 0x08, 0);
            if (extra.isSuccess() && !isBlank(extra.data)) files.put("08R", hex(extra.data));
        }
        if (!select(card, (String) application[1]).isSuccess()) return null;
        JSONArray records = new JSONArray();
        Integer balance = balance(card, 0);
        if (isTUnion && balance != null) {
            Integer overdraft = balance(card, 1);
            if (overdraft != null) balance -= overdraft;
        }
        for (int sfi : (int[]) application[2]) {
            for (int number = 1; number <= 30; number++) {
                Response record = readRecord(card, number, sfi, sfi == 0x1E ? 0 : 0x17);
                if (!record.isSuccess()) break;
                if (isBlank(record.data)) continue;
                records.put(new JSONObject().put("sfi", sfi).put("hex", hex(record.data)));
            }
        }
        if (balance == null && records.length() == 0) return null;
        if (isLingnan) assignYears(records);
        wallet.put("application", application[0]);
        if (balance != null) wallet.put("balance", balance.intValue());
        return wallet.put("files", files).put("records", records);
    }

    /** 岭南通的记录只有月日，从新到旧排列；月日反而变大说明跨了一年。 */
    private static void assignYears(JSONArray records) throws JSONException {
        LocalDate today = LocalDate.now(ZoneId.of("Asia/Shanghai"));
        int year = today.getYear(), newer = today.getMonthValue() * 100 + today.getDayOfMonth();
        for (int i = 0; i < records.length(); i++) {
            JSONObject record = records.getJSONObject(i);
            String hex = record.getString("hex");
            if (hex.length() < 40 || !hex.substring(36, 40).matches("[0-9]{4}")) continue;
            int day = Integer.parseInt(hex.substring(36, 40));
            if (day < 101 || day > 1231) continue;
            if (day > newer) year--;
            newer = day;
            record.put("year", year);
        }
    }

    private static void probe(IsoDep card, JSONObject wallet) throws IOException, JSONException {
        String aid = null;
        for (Object[] application : APPLICATIONS) {
            if (application[0].equals(wallet.getString("application"))) aid = (String) application[1];
        }
        Response selection = select(card, aid);
        if (!selection.isSuccess()) return;
        JSONObject files = wallet.getJSONObject("files");
        if (selection.data.length > 0) files.put("FCI", hex(selection.data));
        probeFiles(card, wallet, "");
        // 有的卡不让选主文件，会直接断开
        Response master = transmit(card, new byte[] {0x00, (byte) 0xA4, 0x00, 0x00, 0x02, 0x3F, 0x00, 0x00});
        files.put("MF", master.isSuccess() && master.data.length > 0 ? hex(master.data) : status(master));
        if (master.isSuccess()) probeFiles(card, wallet, "MF");
    }

    private static void probeFiles(IsoDep card, JSONObject wallet, String prefix) throws IOException, JSONException {
        JSONObject files = wallet.getJSONObject("files");
        for (int sfi = 1; sfi <= 30; sfi++) {
            String key = prefix + String.format(Locale.ROOT, "%02X", sfi);
            if (files.has(key) || files.has(key + "R")) continue; // 岭南通的已从另一个应用读到
            Response binary = transmit(card, new byte[] {0x00, (byte) 0xB0, (byte) (0x80 | sfi), 0x00, 0x00});
            if (binary.isSuccess()) {
                if (binary.data.length > 0) files.put(key, hex(binary.data));
                continue;
            }
            if (binary.status == 0x6A82) continue;
            if (prefix.isEmpty() && hasRecords(wallet, sfi)) continue;
            for (int number = 1; number <= 20; number++) {
                Response record = readRecord(card, number, sfi, 0);
                if (!record.isSuccess()) {
                    if (number == 1) files.put(key + "!", status(binary.status == 0x6981 ? record : binary));
                    break;
                }
                if (!isBlank(record.data)) files.put(key + (number == 1 ? "R" : "R" + number), hex(record.data));
            }
        }
    }

    private static boolean hasRecords(JSONObject wallet, int sfi) throws JSONException {
        JSONArray records = wallet.getJSONArray("records");
        for (int i = 0; i < records.length(); i++) if (records.getJSONObject(i).getInt("sfi") == sfi) return true;
        return false;
    }

    private static Response select(IsoDep card, String aid) throws IOException {
        byte[] name = bytes(aid);
        byte[] command = new byte[name.length + 6];
        command[1] = (byte) 0xA4;
        command[2] = 0x04;
        command[4] = (byte) name.length;
        System.arraycopy(name, 0, command, 5, name.length);
        return transmit(card, command);
    }

    private static Response readRecord(IsoDep card, int number, int sfi, int length) throws IOException {
        return transmit(card, new byte[] {0x00, (byte) 0xB2, (byte) number, (byte) (sfi << 3 | 0x04), (byte) length});
    }

    /** 最高位是标志位，其余 31 位为有符号数。 */
    private static Integer balance(IsoDep card, int register) throws IOException {
        Response response = transmit(card, new byte[] {(byte) 0x80, 0x5C, (byte) register, 0x02, 0x04});
        if (!response.isSuccess() || response.data.length < 4) return null;
        int raw = 0;
        for (int i = 0; i < 4; i++) raw = raw << 8 | (response.data[i] & 0xFF);
        return raw == -1 ? null : raw << 1 >> 1;
    }

    /** 6Cxx 换正确的长度重发，61xx 接着取余下的数据。 */
    private static Response transmit(IsoDep card, byte[] command) throws IOException {
        Response response = new Response(card.transceive(command));
        if (response.status >> 8 == 0x6C) {
            byte[] retry = command.clone();
            retry[retry.length - 1] = (byte) response.status;
            response = new Response(card.transceive(retry));
        }
        ByteArrayOutputStream data = new ByteArrayOutputStream();
        data.write(response.data);
        for (int i = 0; i < 256 && response.status >> 8 == 0x61; i++) {
            response = new Response(card.transceive(new byte[] {0x00, (byte) 0xC0, 0x00, 0x00, (byte) response.status}));
            data.write(response.data);
        }
        return new Response(data.toByteArray(), response.status);
    }

    private static final class Response {
        final byte[] data;
        final int status;

        Response(byte[] raw) throws IOException {
            if (raw.length < 2) throw new IOException("短应答");
            data = Arrays.copyOf(raw, raw.length - 2);
            status = (raw[raw.length - 2] & 0xFF) << 8 | (raw[raw.length - 1] & 0xFF);
        }

        Response(byte[] data, int status) {
            this.data = data;
            this.status = status;
        }

        boolean isSuccess() { return status == 0x9000; }
    }

    // 保存与显示

    private void save(JSONObject snapshot) throws IOException, JSONException {
        long now = System.currentTimeMillis();
        snapshot.put("readAt", Instant.ofEpochMilli(now).truncatedTo(ChronoUnit.SECONDS).toString());
        write(new File(getExternalFilesDir(null), "card-" + now + EXTENSION), new JSONObject().put("id", "").put("snapshot", snapshot).toString(2));
    }

    private static void write(File file, String content) throws IOException {
        try (FileOutputStream stream = new FileOutputStream(file)) {
            stream.write(content.getBytes(StandardCharsets.UTF_8));
        }
    }

    private static String identity(JSONArray wallets, Tag tag) throws JSONException {
        for (int i = 0; i < wallets.length(); i++) {
            JSONObject wallet = wallets.getJSONObject(i);
            String info = wallet.getJSONObject("files").optString(wallet.getString("application").equals("wuhan") ? "0A" : "15");
            if (!info.isEmpty()) return wallet.getString("application") + info;
        }
        return hex(tag.getId());
    }

    private static String summary(JSONArray wallets) throws JSONException {
        StringBuilder result = new StringBuilder();
        for (int i = 0; i < wallets.length(); i++) {
            JSONObject wallet = wallets.getJSONObject(i);
            JSONObject files = wallet.getJSONObject("files");
            String name = wallet.getString("application");
            for (Object[] application : APPLICATIONS) if (application[0].equals(name)) name = (String) application[3];
            if (i > 0) result.append('\n');
            result.append(name);
            // 交通联合的卡号在 15 文件第 10–19 字节
            String info = files.optString("15");
            if (wallet.getString("application").equals("tUnion") && info.length() >= 40) result.append(' ').append(info, 36, 40);
            result.append("  ").append(wallet.getJSONArray("records").length()).append(" 条");
            if (wallet.getString("application").equals("tUnion")) result.append(files.has("1AR") ? "  有 1A" : "  无 1A");
        }
        return result.toString();
    }

    /** 单张卡的文件，从旧到新。 */
    private File[] saved() {
        File[] files = getExternalFilesDir(null).listFiles((directory, name) -> name.matches("card-[0-9]+\\.gateline"));
        if (files == null) return new File[0];
        Arrays.sort(files, (a, b) -> Long.compare(a.lastModified(), b.lastModified()));
        return files;
    }

    /** 上次分享之后读的。 */
    private File[] unshared() {
        long last = preferences(this).getLong(SHARED_UNTIL, 0);
        return Arrays.stream(saved()).filter(file -> time(file) > last).toArray(File[]::new);
    }

    /** 文件名里的毫秒时间。 */
    private static long time(File file) {
        return Long.parseLong(file.getName().replaceAll("[^0-9]", ""));
    }

    private static SharedPreferences preferences(Context context) {
        return context.getSharedPreferences("share", MODE_PRIVATE);
    }

    /** 1.2 版没有记分享到哪里，但留着上次合成的文件，以它的时间为准。 */
    private void adoptLastShare() {
        if (preferences(this).contains(SHARED_UNTIL)) return;
        File[] bundles = getExternalFilesDir(null).listFiles((directory, name) -> name.matches("cards-[0-9]+\\.gateline"));
        long last = bundles == null ? 0 : Arrays.stream(bundles).mapToLong(MainActivity::time).max().orElse(0);
        preferences(this).edit().putLong(SHARED_UNTIL, last).apply();
    }

    /** 选了接收的 App 才算分享过，取消的不算。 */
    public static final class ShareReceiver extends BroadcastReceiver {
        @Override
        public void onReceive(Context context, Intent intent) {
            long until = Math.max(intent.getLongExtra(SHARED_UNTIL, 0), preferences(context).getLong(SHARED_UNTIL, 0));
            preferences(context).edit().putLong(SHARED_UNTIL, until).apply();
        }
    }

    /** 合成一个文件：过闸认得多张卡的数组，重复的卡导入时会合并。 */
    private void share(File[] files) {
        if (files.length == 0) return;
        File bundle;
        try {
            JSONArray cards = new JSONArray();
            for (File file : files) cards.put(new JSONObject(new String(Files.readAllBytes(file.toPath()), StandardCharsets.UTF_8)));
            File[] old = getExternalFilesDir(null).listFiles((directory, name) -> name.startsWith("cards-"));
            if (old != null) for (File file : old) file.delete();
            bundle = new File(getExternalFilesDir(null), "cards-" + System.currentTimeMillis() + EXTENSION);
            write(bundle, cards.toString(2));
        } catch (IOException | JSONException error) {
            show("没能分享：" + error.getMessage());
            return;
        }
        Uri uri = CardFileProvider.uri(bundle);
        Intent intent = new Intent(Intent.ACTION_SEND).setType(CardFileProvider.TYPE).putExtra(Intent.EXTRA_STREAM, uri)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        // 接收方按 ClipData 拿到读取权限
        intent.setClipData(android.content.ClipData.newRawUri(null, uri));
        Intent chosen = new Intent(this, ShareReceiver.class).putExtra(SHARED_UNTIL, Arrays.stream(files).mapToLong(MainActivity::time).max().getAsLong());
        // 系统要往里填选了哪个 App，所以得是可变的
        PendingIntent callback = PendingIntent.getBroadcast(this, 0, chosen,
            PendingIntent.FLAG_UPDATE_CURRENT | (Build.VERSION.SDK_INT >= 31 ? PendingIntent.FLAG_MUTABLE : 0));
        startActivity(Intent.createChooser(intent, null, callback.getIntentSender()));
    }

    /** 读完一张，用声音提示，不用盯着屏幕。 */
    private void finish(String message, boolean isDone) {
        show(message);
        tone.startTone(isDone ? ToneGenerator.TONE_PROP_ACK : ToneGenerator.TONE_PROP_NACK, 300);
    }

    private void show(String message) {
        StringBuilder result = new StringBuilder(message);
        if (!done.isEmpty()) result.append("\n\n已读 ").append(done.size()).append(" 张");
        for (String line : done.values()) result.append("\n\n").append(line);
        runOnUiThread(() -> {
            text.setText(result);
            updateButtons();
        });
    }

    private void updateButtons() {
        shareNew.setVisibility(unshared().length > 0 ? View.VISIBLE : View.GONE);
        shareAll.setVisibility(saved().length > 0 ? View.VISIBLE : View.GONE);
    }

    private static boolean isBlank(byte[] data) {
        boolean zeros = true, ones = true;
        for (byte value : data) {
            zeros &= value == 0;
            ones &= value == (byte) 0xFF;
        }
        return zeros || ones;
    }

    private static String status(Response response) { return String.format(Locale.ROOT, "%04X", response.status); }

    private static String hex(byte[] data) {
        StringBuilder result = new StringBuilder(data.length * 2);
        for (byte value : data) result.append(String.format(Locale.ROOT, "%02X", value & 0xFF));
        return result.toString();
    }

    private static byte[] bytes(String hex) {
        byte[] result = new byte[hex.length() / 2];
        for (int i = 0; i < result.length; i++) result[i] = (byte) Integer.parseInt(hex.substring(i * 2, i * 2 + 2), 16);
        return result;
    }
}
