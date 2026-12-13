#include <winsock2.h>
#include <iostream>
#include <fstream>
#include <string>
#include <vector>
#include <unordered_map>
#include <unordered_set>
#include <mutex>
#include "mongoose.h"
#include "json.hpp"
#include <ViGEm/Client.h>

#pragma comment(lib, "ws2_32.lib")

using json = nlohmann::json;

std::string getLocalIp() {
    char hostname[256];
    if (gethostname(hostname, sizeof(hostname)) == -1) return "127.0.0.1";
    struct hostent *host_info = gethostbyname(hostname);
    if (host_info == nullptr) return "127.0.0.1";
    
    std::string fallback = "";
    for (int i = 0; host_info->h_addr_list[i] != 0; ++i) {
        struct in_addr addr;
        memcpy(&addr, host_info->h_addr_list[i], sizeof(struct in_addr));
        std::string ip = inet_ntoa(addr);
        
        if (ip.find("192.168.56.") == 0) continue;
        
        if (ip.find("192.") == 0 || ip.find("10.") == 0 || ip.find("172.") == 0) {
            return ip;
        }
        if (fallback.empty()) fallback = ip;
    }
    return fallback.empty() ? "127.0.0.1" : fallback;
}

// Global Layout State
json g_layouts = json::object();
json g_profiles = json::object();

void loadLayouts() {
    try { std::ifstream ifs("layouts.json"); if(ifs.is_open()) ifs >> g_layouts; } catch(...) {}
    try { std::ifstream ifs("layout_profiles.json"); if(ifs.is_open()) ifs >> g_profiles; } catch(...) {}
}

void saveLayouts() {
    try { std::ofstream ofs("layouts.json"); ofs << g_layouts.dump(4); } catch(...) {}
}

void saveProfiles() {
    try { std::ofstream ofs("layout_profiles.json"); ofs << g_profiles.dump(4); } catch(...) {}
}

// ViGEm Structs
PVIGEM_CLIENT vigem_client;
PVIGEM_TARGET pads[9] = {nullptr};
std::mutex state_mtx;

int rumble_large[9] = {0};
int rumble_small[9] = {0};

void CALLBACK notification_cb(
    PVIGEM_CLIENT Client,
    PVIGEM_TARGET Target,
    UCHAR LargeMotor,
    UCHAR SmallMotor,
    UCHAR LedNumber,
    LPVOID UserData
) {
    int slot = (int)(uintptr_t)UserData;
    if (slot >= 1 && slot <= 8) {
        rumble_large[slot] = LargeMotor;
        rumble_small[slot] = SmallMotor;
    }
}

void CALLBACK ds4_notification_cb(
    PVIGEM_CLIENT Client,
    PVIGEM_TARGET Target,
    UCHAR LargeMotor,
    UCHAR SmallMotor,
    DS4_LIGHTBAR_COLOR LightbarColor,
    LPVOID UserData
) {
    int slot = (int)(uintptr_t)UserData;
    if (slot >= 1 && slot <= 8) {
        rumble_large[slot] = LargeMotor;
        rumble_small[slot] = SmallMotor;
    }
}

void resetPad(int slot) {
    if (pads[slot] != nullptr) {
        XUSB_REPORT nullReport = {0};
        vigem_target_x360_update(vigem_client, pads[slot], nullReport);
    }
}

// Websocket / HTTP Handling
static void fn(struct mg_connection *c, int ev, void *ev_data) {
  if (ev == MG_EV_HTTP_MSG) {
    struct mg_http_message *hm = (struct mg_http_message *) ev_data;
    
    struct mg_str *ws_hdr = mg_http_get_header(hm, "Upgrade");
    if (ws_hdr != NULL) {
      mg_ws_upgrade(c, hm, NULL);
    }
    else if (mg_match(hm->uri, mg_str("/"), NULL) || mg_match(hm->uri, mg_str("/controller"), NULL)) {
      struct mg_http_serve_opts opts = {};
      opts.root_dir = ".";
      mg_http_serve_file(c, hm, "controller.html", &opts);
    } 
    else if (mg_match(hm->uri, mg_str("/dashboard"), NULL)) {
      struct mg_http_serve_opts opts = {};
      opts.root_dir = ".";
      mg_http_serve_file(c, hm, "dashboard.html", &opts);
    }
    else if (mg_match(hm->uri, mg_str("/sw.js"), NULL)) {
      struct mg_http_serve_opts opts = {};
      opts.root_dir = ".";
      mg_http_serve_file(c, hm, "sw.js", &opts);
    }
    else if (mg_match(hm->uri, mg_str("/manifest.json"), NULL)) {
      struct mg_http_serve_opts opts = {};
      opts.root_dir = ".";
      mg_http_serve_file(c, hm, "manifest.json", &opts);
    }
    else if (mg_match(hm->uri, mg_str("/pair.json"), NULL)) {
      std::string ip = getLocalIp();
      std::string res = "{\"host\":\"" + ip + "\"}";
      mg_http_reply(c, 200, "Content-Type: application/json\r\n", "%s", res.c_str());
    }
  } else if (ev == MG_EV_WS_MSG) {
    struct mg_ws_message *wm = (struct mg_ws_message *) ev_data;
    std::string msg((char*)wm->data.buf, wm->data.len);
    try {
        json raw = json::parse(msg);
        std::string type = raw["type"].get<std::string>();

        if (type == "hello") {
            json welcome = {{"type", "welcome"}, {"connection", {{"host", getLocalIp()}}}};
            std::string out = welcome.dump();
            mg_ws_send(c, out.c_str(), out.length(), WEBSOCKET_OP_TEXT);

            // Immediately push Layout Profiles to newly connected client before join
            json arr = json::array();
            for (auto& el : g_profiles.items()) arr.push_back(el.value());
            json p_msg = {{"type", "layout_profiles"}, {"profiles", arr}};
            std::string p_out = p_msg.dump();
            mg_ws_send(c, p_out.c_str(), p_out.length(), WEBSOCKET_OP_TEXT);
        }
        else if (type == "state_request") {
            json players = json::array();
            for (int i = 1; i <= 8; i++) {
                if (pads[i] != nullptr) {
                    players.push_back({
                        {"slot", i},
                        {"name", "P" + std::to_string(i)},
                        {"connected", true},
                        {"mode", "GAMEPAD"}
                    });
                }
            }
            json state = {{"type", "lobby_update"}, {"players", players}};
            std::string out = state.dump();
            mg_ws_send(c, out.c_str(), out.length(), WEBSOCKET_OP_TEXT);
        }
        else if (type == "join") {
            int slot = raw.value("slot", 1);
            if (slot >= 1 && slot <= 8) {
               if (pads[slot] == nullptr) {
                   if (slot <= 4) {
                       pads[slot] = vigem_target_x360_alloc();
                       vigem_target_add(vigem_client, pads[slot]);
                       vigem_target_x360_register_notification(vigem_client, pads[slot], notification_cb, (LPVOID)(uintptr_t)slot);
                   } else {
                       pads[slot] = vigem_target_ds4_alloc();
                       vigem_target_add(vigem_client, pads[slot]);
                       vigem_target_ds4_register_notification(vigem_client, pads[slot], ds4_notification_cb, (LPVOID)(uintptr_t)slot);
                   }
               }
               json joined = {{"type", "joined"}, {"slot", slot}, {"color", "#3a86ff"}};
               std::string out = joined.dump();
               mg_ws_send(c, out.c_str(), out.length(), WEBSOCKET_OP_TEXT);

               // Broadcast lobby update to all clients
               json players = json::array();
               for (int i = 1; i <= 8; i++) {
                   if (pads[i] != nullptr) {
                       players.push_back({
                           {"slot", i},
                           {"name", "P" + std::to_string(i)},
                           {"connected", true},
                           {"mode", "GAMEPAD"}
                       });
                   }
               }
               json state = {{"type", "lobby_update"}, {"players", players}};
               std::string lobbyOut = state.dump();
               for (struct mg_connection *t = c->mgr->conns; t != NULL; t = t->next) {
                 if (t->is_websocket) mg_ws_send(t, lobbyOut.c_str(), lobbyOut.length(), WEBSOCKET_OP_TEXT);
               }

               // Send layouts to joined user
               json s_layout = g_layouts.contains(std::to_string(slot)) ? g_layouts[std::to_string(slot)] : json::object();
               json l_msg = {{"type", "layout_update"}, {"slot", slot}, {"layout", s_layout}};
               std::string l_out = l_msg.dump();
               mg_ws_send(c, l_out.c_str(), l_out.length(), WEBSOCKET_OP_TEXT);
               
               json arr = json::array();
               for (auto& el : g_profiles.items()) arr.push_back(el.value());
               json p_msg = {{"type", "layout_profiles"}, {"profiles", arr}};
               std::string p_out = p_msg.dump();
               mg_ws_send(c, p_out.c_str(), p_out.length(), WEBSOCKET_OP_TEXT);
            }
        }
        else if (type == "layout_save") {
            int slot = raw.value("slot", 1);
            g_layouts[std::to_string(slot)] = raw["layout"];
            saveLayouts();
            
            json syncMsg = {{"type", "layout_update"}, {"slot", slot}, {"layout", g_layouts[std::to_string(slot)]}};
            std::string out = syncMsg.dump();
            mg_ws_send(c, out.c_str(), out.length(), WEBSOCKET_OP_TEXT);
            
            json fbMsg = {{"type", "layout_saved"}, {"slot", slot}};
            std::string fb = fbMsg.dump();
            mg_ws_send(c, fb.c_str(), fb.length(), WEBSOCKET_OP_TEXT);
        }
        else if (type == "layout_profile_save") {
            int slot = raw.value("slot", 1);
            std::string name = raw.value("name", "Preset");
            std::string pid = "prof_" + std::to_string(time(0));
            json newProf = {
                {"id", pid},
                {"name", name},
                {"owner", "P" + std::to_string(slot)},
                {"layout", raw["layout"]}
            };
            g_profiles[pid] = newProf;
            saveProfiles();
            
            json fbMsg = {{"type", "layout_profile_saved"}, {"name", name}};
            std::string fb = fbMsg.dump();
            mg_ws_send(c, fb.c_str(), fb.length(), WEBSOCKET_OP_TEXT);
            
            json arr = json::array();
            for (auto& el : g_profiles.items()) arr.push_back(el.value());
            json profMsg = {{"type", "layout_profiles"}, {"profiles", arr}};
            std::string out = profMsg.dump();
            for (struct mg_connection *t = c->mgr->conns; t != NULL; t = t->next) {
                 if (t->is_websocket) mg_ws_send(t, out.c_str(), out.length(), WEBSOCKET_OP_TEXT);
            }
        }
        else if (type == "layout_profile_load") {
            int slot = raw.value("slot", 1);
            std::string pid = raw.value("id", "");
            if (g_profiles.contains(pid)) {
                std::string owner = g_profiles[pid].value("owner", "Shared");
                std::string name = g_profiles[pid].value("name", "Preset");
                
                g_layouts[std::to_string(slot)] = g_profiles[pid]["layout"];
                saveLayouts();
                
                json fbMsg = {{"type", "layout_profile_loaded"}, {"name", name}, {"owner", owner}};
                std::string fb = fbMsg.dump();
                mg_ws_send(c, fb.c_str(), fb.length(), WEBSOCKET_OP_TEXT);
                
                json syncMsg = {{"type", "layout_update"}, {"slot", slot}, {"layout", g_profiles[pid]["layout"]}};
                std::string out = syncMsg.dump();
                mg_ws_send(c, out.c_str(), out.length(), WEBSOCKET_OP_TEXT);
            }
        }
        else if (type == "batch") {
            int slot = raw.value("slot", 0);
            if (slot >= 1 && slot <= 8 && pads[slot] != nullptr) {
                std::lock_guard<std::mutex> lock(state_mtx);
                if (slot <= 4) {
                    XUSB_REPORT report = {0};
                    
                    auto btns = raw["btn"];
                    for (auto& b : btns) {
                         std::string btn = b.get<std::string>();
                         if (btn == "A") report.wButtons |= XUSB_GAMEPAD_A;
                         if (btn == "B") report.wButtons |= XUSB_GAMEPAD_B;
                         if (btn == "X") report.wButtons |= XUSB_GAMEPAD_X;
                         if (btn == "Y") report.wButtons |= XUSB_GAMEPAD_Y;
                         if (btn == "UP") report.wButtons |= XUSB_GAMEPAD_DPAD_UP;
                         if (btn == "DOWN") report.wButtons |= XUSB_GAMEPAD_DPAD_DOWN;
                         if (btn == "LEFT") report.wButtons |= XUSB_GAMEPAD_DPAD_LEFT;
                         if (btn == "RIGHT") report.wButtons |= XUSB_GAMEPAD_DPAD_RIGHT;
                         if (btn == "LB") report.wButtons |= XUSB_GAMEPAD_LEFT_SHOULDER;
                         if (btn == "RB") report.wButtons |= XUSB_GAMEPAD_RIGHT_SHOULDER;
                         if (btn == "START") report.wButtons |= XUSB_GAMEPAD_START;
                         if (btn == "BACK") report.wButtons |= XUSB_GAMEPAD_BACK;
                         if (btn == "TAUNT") report.wButtons |= XUSB_GAMEPAD_GUIDE;
                         if (btn == "LS") report.wButtons |= XUSB_GAMEPAD_LEFT_THUMB;
                         if (btn == "RS") report.wButtons |= XUSB_GAMEPAD_RIGHT_THUMB;
                         if (btn == "LT") report.bLeftTrigger = 255;
                         if (btn == "RT") report.bRightTrigger = 255;
                    }

                    if (raw.contains("lx")) {
                        float lx = raw["lx"].get<float>();
                        report.sThumbLX = (short)(lx * 32767);
                    }
                    if (raw.contains("ly")) {
                        float ly = raw["ly"].get<float>();
                        report.sThumbLY = (short)(ly * -32767);
                    }
                    if (raw.contains("rx")) {
                        float rx = raw["rx"].get<float>();
                        report.sThumbRX = (short)(rx * 32767);
                    }
                    if (raw.contains("ry")) {
                        float ry = raw["ry"].get<float>();
                        report.sThumbRY = (short)(ry * -32767);
                    }

                    vigem_target_x360_update(vigem_client, pads[slot], report);
                } else {
                    DS4_REPORT report;
                    DS4_REPORT_INIT(&report);
                    
                    auto btns = raw["btn"];
                    bool up = false, down = false, left = false, right = false;
                    for (auto& b : btns) {
                         std::string btn = b.get<std::string>();
                         if (btn == "A") report.wButtons |= DS4_BUTTON_CROSS;
                         if (btn == "B") report.wButtons |= DS4_BUTTON_CIRCLE;
                         if (btn == "X") report.wButtons |= DS4_BUTTON_SQUARE;
                         if (btn == "Y") report.wButtons |= DS4_BUTTON_TRIANGLE;
                         if (btn == "UP") up = true;
                         if (btn == "DOWN") down = true;
                         if (btn == "LEFT") left = true;
                         if (btn == "RIGHT") right = true;
                         if (btn == "LB") report.wButtons |= DS4_BUTTON_SHOULDER_LEFT;
                         if (btn == "RB") report.wButtons |= DS4_BUTTON_SHOULDER_RIGHT;
                         if (btn == "START") report.wButtons |= DS4_BUTTON_OPTIONS;
                         if (btn == "BACK") report.wButtons |= DS4_BUTTON_SHARE;
                         if (btn == "TAUNT") report.bSpecial |= DS4_SPECIAL_BUTTON_PS;
                         if (btn == "LS") report.wButtons |= DS4_BUTTON_THUMB_LEFT;
                         if (btn == "RS") report.wButtons |= DS4_BUTTON_THUMB_RIGHT;
                         if (btn == "LT") report.bTriggerL = 255;
                         if (btn == "RT") report.bTriggerR = 255;
                    }

                    if (up && right) DS4_SET_DPAD(&report, DS4_BUTTON_DPAD_NORTHEAST);
                    else if (up && left) DS4_SET_DPAD(&report, DS4_BUTTON_DPAD_NORTHWEST);
                    else if (down && right) DS4_SET_DPAD(&report, DS4_BUTTON_DPAD_SOUTHEAST);
                    else if (down && left) DS4_SET_DPAD(&report, DS4_BUTTON_DPAD_SOUTHWEST);
                    else if (up) DS4_SET_DPAD(&report, DS4_BUTTON_DPAD_NORTH);
                    else if (down) DS4_SET_DPAD(&report, DS4_BUTTON_DPAD_SOUTH);
                    else if (left) DS4_SET_DPAD(&report, DS4_BUTTON_DPAD_WEST);
                    else if (right) DS4_SET_DPAD(&report, DS4_BUTTON_DPAD_EAST);

                    if (raw.contains("lx")) {
                        float lx = raw["lx"].get<float>();
                        report.bThumbLX = (BYTE)(128 + lx * 127);
                    }
                    if (raw.contains("ly")) {
                        float ly = raw["ly"].get<float>();
                        report.bThumbLY = (BYTE)(128 + ly * -127);
                    }
                    if (raw.contains("rx")) {
                        float rx = raw["rx"].get<float>();
                        report.bThumbRX = (BYTE)(128 + rx * 127);
                    }
                    if (raw.contains("ry")) {
                        float ry = raw["ry"].get<float>();
                        report.bThumbRY = (BYTE)(128 + ry * -127);
                    }

                    vigem_target_ds4_update(vigem_client, pads[slot], report);
                }
            }
        }
    } catch (...) {
        // Drop malformed
    }
  } else if (ev == MG_EV_CLOSE) {
     // A more robust implementation would map connection objects to slots and reset them.
  }
}

int main() {
    std::cout << "Starting VController C++ Core Engine..." << std::endl;
    loadLayouts();
    
    vigem_client = vigem_alloc();
    if (vigem_connect(vigem_client) != VIGEM_ERROR_NONE) {
        std::cerr << "Driver err: Ensure ViGEmBus is installed!" << std::endl;
        return -1;
    }
    std::cout << "[GAMEPAD] ViGEmBus mapped native link!" << std::endl;

    struct mg_mgr mgr;
    mg_mgr_init(&mgr);
    mg_http_listen(&mgr, "http://0.0.0.0:3000", fn, NULL);
    std::cout << "[NETWORK] Listening heavily on PWA Port 3000..." << std::endl;
    
    // Auto-launch the dashboard in the default browser using LAN IP
    std::string launchCmd = "start http://" + getLocalIp() + ":3000/dashboard";
    system(launchCmd.c_str());
    
    for (;;) {
      mg_mgr_poll(&mgr, 10); // Super fast tight polling loop
      
      for(int i=1; i<=8; i++) {
          if (rumble_large[i] > 0 || rumble_small[i] > 0) {
              json rMsg = {{"type", "rumble"}, {"slot", i}, {"large", rumble_large[i]}, {"small", rumble_small[i]}};
              std::string out = rMsg.dump();
              for (struct mg_connection *t = mgr.conns; t != NULL; t = t->next) {
                 if (t->is_websocket) mg_ws_send(t, out.c_str(), out.length(), WEBSOCKET_OP_TEXT);
              }
              rumble_large[i] = 0;
              rumble_small[i] = 0;
          }
      }
    }

    mg_mgr_free(&mgr);
    for (int i=1; i<=8; i++) {
        if (pads[i]) vigem_target_remove(vigem_client, pads[i]);
    }
    vigem_disconnect(vigem_client);
    vigem_free(vigem_client);

    return 0;
}
