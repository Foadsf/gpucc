#pragma once
// The names of the system registers of AArch64 (mrs, msr) and of the operations ic, dc, at and tlbi, with their place in the
// instruction: op1, CRn, CRm and op2 from bit 0 on, above them the low bit of op0. Registers that come in numbered rows are
// computed in host_a64_asm.hpp, and every other one has a name such as s3_0_c1_c2_3.
#include <cstdint>

namespace host_mini_asm {
namespace a64 {

struct SystemName { const char* name; uint16_t code; };

static const SystemName SYSTEM_REGISTERS[] = {
    {"osdtrrx_el1", 2}, {"mdccint_el1", 16}, {"mdscr_el1", 18}, {"osdtrtx_el1", 26}, {"mdselr_el1", 34}, {"oseccr_el1", 50}, {"mdrar_el1", 128},
    {"oslsr_el1", 140}, {"osdlr_el1", 156}, {"dbgprcr_el1", 164}, {"dbgclaimset_el1", 966}, {"dbgclaimclr_el1", 974}, {"dbgauthstatus_el1", 1014},
    {"pmicntsvr_el1", 1888}, {"mdccsr_el0", 6152}, {"dbgdtr_el0", 6176}, {"dbgdtrrx_el0", 6184}, {"dbgvcr32_el2", 8248}, {"midr_el1", 16384},
    {"mpidr_el1", 16389}, {"revidr_el1", 16390}, {"id_pfr0_el1", 16392}, {"id_pfr1_el1", 16393}, {"id_dfr0_el1", 16394}, {"id_afr0_el1", 16395},
    {"id_mmfr0_el1", 16396}, {"id_mmfr1_el1", 16397}, {"id_mmfr2_el1", 16398}, {"id_mmfr3_el1", 16399}, {"id_isar0_el1", 16400},
    {"id_isar1_el1", 16401}, {"id_isar2_el1", 16402}, {"id_isar3_el1", 16403}, {"id_isar4_el1", 16404}, {"id_isar5_el1", 16405},
    {"id_mmfr4_el1", 16406}, {"id_isar6_el1", 16407}, {"mvfr0_el1", 16408}, {"mvfr1_el1", 16409}, {"mvfr2_el1", 16410}, {"id_pfr2_el1", 16412},
    {"id_dfr1_el1", 16413}, {"id_mmfr5_el1", 16414}, {"id_aa64pfr0_el1", 16416}, {"id_aa64pfr1_el1", 16417}, {"id_aa64pfr2_el1", 16418},
    {"id_aa64dfr0_el1", 16424}, {"id_aa64dfr1_el1", 16425}, {"id_aa64dfr2_el1", 16426}, {"id_aa64afr0_el1", 16428}, {"id_aa64afr1_el1", 16429},
    {"id_aa64isar0_el1", 16432}, {"id_aa64isar1_el1", 16433}, {"id_aa64isar2_el1", 16434}, {"id_aa64isar3_el1", 16435}, {"id_aa64mmfr0_el1", 16440},
    {"id_aa64mmfr1_el1", 16441}, {"id_aa64mmfr2_el1", 16442}, {"id_aa64mmfr3_el1", 16443}, {"id_aa64mmfr4_el1", 16444}, {"sctlr_el1", 16512},
    {"actlr_el1", 16513}, {"cpacr_el1", 16514}, {"sctlr2_el1", 16515}, {"rgsr_el1", 16517}, {"gcr_el1", 16518}, {"trfcr_el1", 16529},
    {"ttbr0_el1", 16640}, {"ttbr1_el1", 16641}, {"tcr_el1", 16642}, {"tcr2_el1", 16643}, {"apiakeylo_el1", 16648}, {"apiakeyhi_el1", 16649},
    {"apibkeylo_el1", 16650}, {"apibkeyhi_el1", 16651}, {"apdakeylo_el1", 16656}, {"apdakeyhi_el1", 16657}, {"apdbkeylo_el1", 16658},
    {"apdbkeyhi_el1", 16659}, {"apgakeylo_el1", 16664}, {"apgakeyhi_el1", 16665}, {"spsr_el1", 16896}, {"elr_el1", 16897}, {"sp_el0", 16904},
    {"spsel", 16912}, {"currentel", 16914}, {"pan", 16915}, {"uao", 16916}, {"pm", 16921}, {"icc_pmr_el1", 16944}, {"afsr0_el1", 17032},
    {"afsr1_el1", 17033}, {"esr_el1", 17040}, {"erridr_el1", 17048}, {"errselr_el1", 17049}, {"erxfr_el1", 17056}, {"erxctlr_el1", 17057},
    {"erxstatus_el1", 17058}, {"erxaddr_el1", 17059}, {"erxpfgf_el1", 17060}, {"erxpfgctl_el1", 17061}, {"erxpfgcdn_el1", 17062},
    {"erxmisc0_el1", 17064}, {"erxmisc1_el1", 17065}, {"erxmisc2_el1", 17066}, {"erxmisc3_el1", 17067}, {"tfsr_el1", 17072}, {"tfsre0_el1", 17073},
    {"far_el1", 17152}, {"par_el1", 17312}, {"pmscr_el1", 17608}, {"pmsicr_el1", 17610}, {"pmsirr_el1", 17611}, {"pmsfcr_el1", 17612},
    {"pmsevfr_el1", 17613}, {"pmslatfr_el1", 17614}, {"pmsidr_el1", 17615}, {"pmblimitr_el1", 17616}, {"pmbptr_el1", 17617}, {"pmbsr_el1", 17619},
    {"pmsdsfr_el1", 17620}, {"pmbidr_el1", 17623}, {"trblimitr_el1", 17624}, {"trbptr_el1", 17625}, {"trbbaser_el1", 17626}, {"trbsr_el1", 17627},
    {"trbmar_el1", 17628}, {"trbtrg_el1", 17630}, {"trbidr_el1", 17631}, {"pmsscr_el1", 17643}, {"pmintenset_el1", 17649}, {"pmintenclr_el1", 17650},
    {"pmuacr_el1", 17652}, {"pmecr_el1", 17653}, {"pmmir_el1", 17654}, {"pmiar_el1", 17655}, {"mair_el1", 17680}, {"mair2_el1", 17681},
    {"pir_el1", 17683}, {"amair_el1", 17688}, {"amair2_el1", 17689}, {"lorea_el1", 17697}, {"lorn_el1", 17698}, {"lorc_el1", 17699},
    {"mpamidr_el1", 17700}, {"lorid_el1", 17703}, {"mpam1_el1", 17704}, {"mpam0_el1", 17705}, {"vbar_el1", 17920}, {"rvbar_el1", 17921},
    {"rmr_el1", 17922}, {"isr_el1", 17928}, {"disr_el1", 17929}, {"icc_iar0_el1", 17984}, {"icc_hppir0_el1", 17986}, {"icc_bpr0_el1", 17987},
    {"icc_ap0r0_el1", 17988}, {"icc_ap0r1_el1", 17989}, {"icc_ap0r2_el1", 17990}, {"icc_ap0r3_el1", 17991}, {"icc_ap1r0_el1", 17992},
    {"icc_ap1r1_el1", 17993}, {"icc_ap1r2_el1", 17994}, {"icc_ap1r3_el1", 17995}, {"icc_rpr_el1", 18011}, {"icc_iar1_el1", 18016},
    {"icc_hppir1_el1", 18018}, {"icc_bpr1_el1", 18019}, {"icc_ctlr_el1", 18020}, {"icc_sre_el1", 18021}, {"icc_igrpen0_el1", 18022},
    {"icc_igrpen1_el1", 18023}, {"contextidr_el1", 18049}, {"tpidr_el1", 18052}, {"scxtnum_el1", 18055}, {"cntkctl_el1", 18184},
    {"ccsidr_el1", 18432}, {"clidr_el1", 18433}, {"ccsidr2_el1", 18434}, {"gmid_el1", 18436}, {"aidr_el1", 18439}, {"csselr_el1", 20480},
    {"ctr_el0", 22529}, {"dczid_el0", 22535}, {"rndr", 22816}, {"rndrrs", 22817}, {"nzcv", 23056}, {"daif", 23057}, {"dit", 23061}, {"ssbs", 23062},
    {"tco", 23063}, {"fpcr", 23072}, {"fpsr", 23073}, {"dspsr_el0", 23080}, {"dlr_el0", 23081}, {"pmcr_el0", 23776}, {"pmcntenset_el0", 23777},
    {"pmcntenclr_el0", 23778}, {"pmovsclr_el0", 23779}, {"pmselr_el0", 23781}, {"pmceid0_el0", 23782}, {"pmceid1_el0", 23783}, {"pmccntr_el0", 23784},
    {"pmxevtyper_el0", 23785}, {"pmxevcntr_el0", 23786}, {"pmuserenr_el0", 23792}, {"pmovsset_el0", 23795}, {"tpidr_el0", 24194},
    {"tpidrro_el0", 24195}, {"scxtnum_el0", 24199}, {"amcr_el0", 24208}, {"amcfgr_el0", 24209}, {"amcgcr_el0", 24210}, {"amuserenr_el0", 24211},
    {"amcntenclr0_el0", 24212}, {"amcntenset0_el0", 24213}, {"amcntenclr1_el0", 24216}, {"amcntenset1_el0", 24217}, {"cntfrq_el0", 24320},
    {"cntpct_el0", 24321}, {"cntvct_el0", 24322}, {"cntp_tval_el0", 24336}, {"cntp_ctl_el0", 24337}, {"cntp_cval_el0", 24338},
    {"cntv_tval_el0", 24344}, {"cntv_ctl_el0", 24345}, {"cntv_cval_el0", 24346}, {"pmccfiltr_el0", 24447}, {"vpidr_el2", 24576},
    {"vmpidr_el2", 24581}, {"sctlr_el2", 24704}, {"actlr_el2", 24705}, {"sctlr2_el2", 24707}, {"hcr_el2", 24712}, {"mdcr_el2", 24713},
    {"cptr_el2", 24714}, {"hstr_el2", 24715}, {"hacr_el2", 24719}, {"trfcr_el2", 24721}, {"sder32_el2", 24729}, {"ttbr0_el2", 24832},
    {"ttbr1_el2", 24833}, {"tcr_el2", 24834}, {"tcr2_el2", 24835}, {"vttbr_el2", 24840}, {"vtcr_el2", 24842}, {"vncr_el2", 24848},
    {"hdbssbr_el2", 24858}, {"hdbssprod_el2", 24859}, {"hacdbsbr_el2", 24860}, {"hacdbscons_el2", 24861}, {"vsttbr_el2", 24880}, {"vstcr_el2", 24882},
    {"dacr32_el2", 24960}, {"spsr_el2", 25088}, {"elr_el2", 25089}, {"sp_el1", 25096}, {"spsr_irq", 25112}, {"spsr_abt", 25113}, {"spsr_und", 25114},
    {"spsr_fiq", 25115}, {"ifsr32_el2", 25217}, {"afsr0_el2", 25224}, {"afsr1_el2", 25225}, {"esr_el2", 25232}, {"vsesr_el2", 25235},
    {"fpexc32_el2", 25240}, {"tfsr_el2", 25264}, {"far_el2", 25344}, {"hpfar_el2", 25348}, {"pmscr_el2", 25800}, {"mair2_el2", 25865},
    {"mair_el2", 25872}, {"pir_el2", 25875}, {"amair_el2", 25880}, {"amair2_el2", 25881}, {"mpamhcr_el2", 25888}, {"mpamvpmv_el2", 25889},
    {"mpam2_el2", 25896}, {"mpamvpm0_el2", 25904}, {"mpamvpm1_el2", 25905}, {"mpamvpm2_el2", 25906}, {"mpamvpm3_el2", 25907}, {"mpamvpm4_el2", 25908},
    {"mpamvpm5_el2", 25909}, {"mpamvpm6_el2", 25910}, {"mpamvpm7_el2", 25911}, {"vbar_el2", 26112}, {"rvbar_el2", 26113}, {"rmr_el2", 26114},
    {"vdisr_el2", 26121}, {"ich_ap0r0_el2", 26176}, {"ich_ap0r1_el2", 26177}, {"ich_ap0r2_el2", 26178}, {"ich_ap0r3_el2", 26179},
    {"ich_ap1r0_el2", 26184}, {"ich_ap1r1_el2", 26185}, {"ich_ap1r2_el2", 26186}, {"ich_ap1r3_el2", 26187}, {"icc_sre_el2", 26189},
    {"ich_hcr_el2", 26200}, {"ich_vtr_el2", 26201}, {"ich_misr_el2", 26202}, {"ich_eisr_el2", 26203}, {"ich_elrsr_el2", 26205},
    {"ich_vmcr_el2", 26207}, {"ich_lr0_el2", 26208}, {"ich_lr1_el2", 26209}, {"ich_lr2_el2", 26210}, {"ich_lr3_el2", 26211}, {"ich_lr4_el2", 26212},
    {"ich_lr5_el2", 26213}, {"ich_lr6_el2", 26214}, {"ich_lr7_el2", 26215}, {"ich_lr8_el2", 26216}, {"ich_lr9_el2", 26217}, {"ich_lr10_el2", 26218},
    {"ich_lr11_el2", 26219}, {"ich_lr12_el2", 26220}, {"ich_lr13_el2", 26221}, {"ich_lr14_el2", 26222}, {"ich_lr15_el2", 26223},
    {"contextidr_el2", 26241}, {"tpidr_el2", 26242}, {"scxtnum_el2", 26247}, {"cntvoff_el2", 26371}, {"cnthctl_el2", 26376},
    {"cnthp_tval_el2", 26384}, {"cnthp_ctl_el2", 26385}, {"cnthp_cval_el2", 26386}, {"cnthv_tval_el2", 26392}, {"cnthv_ctl_el2", 26393},
    {"cnthv_cval_el2", 26394}, {"cnthvs_tval_el2", 26400}, {"cnthvs_ctl_el2", 26401}, {"cnthvs_cval_el2", 26402}, {"cnthps_tval_el2", 26408},
    {"cnthps_ctl_el2", 26409}, {"cnthps_cval_el2", 26410}, {"sctlr_el12", 26752}, {"cpacr_el12", 26754}, {"sctlr2_el12", 26755},
    {"trfcr_el12", 26769}, {"ttbr0_el12", 26880}, {"ttbr1_el12", 26881}, {"tcr_el12", 26882}, {"tcr2_el12", 26883}, {"spsr_el12", 27136},
    {"elr_el12", 27137}, {"afsr0_el12", 27272}, {"afsr1_el12", 27273}, {"esr_el12", 27280}, {"tfsr_el12", 27312}, {"far_el12", 27392},
    {"pmscr_el12", 27848}, {"mair_el12", 27920}, {"mair2_el12", 27921}, {"pir_el12", 27923}, {"amair_el12", 27928}, {"amair2_el12", 27929},
    {"mpam1_el12", 27944}, {"vbar_el12", 28160}, {"contextidr_el12", 28289}, {"scxtnum_el12", 28295}, {"cntkctl_el12", 28424},
    {"cntp_tval_el02", 28432}, {"cntp_ctl_el02", 28433}, {"cntp_cval_el02", 28434}, {"cntv_tval_el02", 28440}, {"cntv_ctl_el02", 28441},
    {"cntv_cval_el02", 28442}, {"sctlr_el3", 28800}, {"actlr_el3", 28801}, {"sctlr2_el3", 28803}, {"scr_el3", 28808}, {"sder32_el3", 28809},
    {"cptr_el3", 28810}, {"mdcr_el3", 28825}, {"ttbr0_el3", 28928}, {"tcr_el3", 28930}, {"spsr_el3", 29184}, {"elr_el3", 29185}, {"sp_el2", 29192},
    {"afsr0_el3", 29320}, {"afsr1_el3", 29321}, {"esr_el3", 29328}, {"tfsr_el3", 29360}, {"far_el3", 29440}, {"mfar_el3", 29445},
    {"mair2_el3", 29961}, {"mair_el3", 29968}, {"pir_el3", 29971}, {"amair_el3", 29976}, {"amair2_el3", 29977}, {"mpam3_el3", 29992},
    {"vbar_el3", 30208}, {"rvbar_el3", 30209}, {"rmr_el3", 30210}, {"icc_ctlr_el3", 30308}, {"icc_sre_el3", 30309}, {"icc_igrpen1_el3", 30311},
    {"tpidr_el3", 30338}, {"scxtnum_el3", 30343}, {"cntps_tval_el1", 32528}, {"cntps_ctl_el1", 32529}, {"cntps_cval_el1", 32530}, {"oslar_el1", 132},
    {"dbgdtrtx_el0", 6184}, {"icc_eoir0_el1", 17985}, {"icc_dir_el1", 18009}, {"icc_sgi1r_el1", 18013}, {"icc_asgi1r_el1", 18014},
    {"icc_sgi0r_el1", 18015}, {"icc_eoir1_el1", 18017}, {"pmswinc_el0", 23780}, {"pmzr_el0", 23788},
};

// 0x8000: with a register behind it
static const SystemName IC_OPERATIONS[] = {
    {"ialluis", 0x388}, {"iallu", 0x3a8}, {"ivau", 0x9ba9},
};

// 0x8000: with a register behind it
static const SystemName DC_OPERATIONS[] = {
    {"ivac", 0x83b1}, {"isw", 0x83b2}, {"igvac", 0x83b3}, {"igsw", 0x83b4}, {"igdvac", 0x83b5}, {"igdsw", 0x83b6}, {"csw", 0x83d2}, {"cgsw", 0x83d4},
    {"cgdsw", 0x83d6}, {"cisw", 0x83f2}, {"cigsw", 0x83f4}, {"cigdsw", 0x83f6}, {"zva", 0x9ba1}, {"gva", 0x9ba3}, {"gzva", 0x9ba4}, {"cvac", 0x9bd1},
    {"cgvac", 0x9bd3}, {"cgdvac", 0x9bd5}, {"cvau", 0x9bd9}, {"cvap", 0x9be1}, {"cgvap", 0x9be3}, {"cgdvap", 0x9be5}, {"cvadp", 0x9be9},
    {"cgvadp", 0x9beb}, {"cgdvadp", 0x9bed}, {"civac", 0x9bf1}, {"cigvac", 0x9bf3}, {"cigdvac", 0x9bf5},
};

// 0x8000: with a register behind it
static const SystemName AT_OPERATIONS[] = {
    {"s1e1r", 0x83c0}, {"s1e1w", 0x83c1}, {"s1e0r", 0x83c2}, {"s1e0w", 0x83c3}, {"s1e1rp", 0x83c8}, {"s1e1wp", 0x83c9}, {"s1e2r", 0xa3c0},
    {"s1e2w", 0xa3c1}, {"s12e1r", 0xa3c4}, {"s12e1w", 0xa3c5}, {"s12e0r", 0xa3c6}, {"s12e0w", 0xa3c7}, {"s1e3r", 0xb3c0}, {"s1e3w", 0xb3c1},
};

// 0x8000: with a register behind it
static const SystemName TLBI_OPERATIONS[] = {
    {"vmalle1os", 0x408}, {"vae1os", 0x8409}, {"aside1os", 0x840a}, {"vaae1os", 0x840b}, {"vale1os", 0x840d}, {"vaale1os", 0x840f},
    {"rvae1is", 0x8411}, {"rvaae1is", 0x8413}, {"rvale1is", 0x8415}, {"rvaale1is", 0x8417}, {"vmalle1is", 0x418}, {"vae1is", 0x8419},
    {"aside1is", 0x841a}, {"vaae1is", 0x841b}, {"vale1is", 0x841d}, {"vaale1is", 0x841f}, {"rvae1os", 0x8429}, {"rvaae1os", 0x842b},
    {"rvale1os", 0x842d}, {"rvaale1os", 0x842f}, {"rvae1", 0x8431}, {"rvaae1", 0x8433}, {"rvale1", 0x8435}, {"rvaale1", 0x8437}, {"vmalle1", 0x438},
    {"vae1", 0x8439}, {"aside1", 0x843a}, {"vaae1", 0x843b}, {"vale1", 0x843d}, {"vaale1", 0x843f}, {"ipas2e1is", 0xa401}, {"ripas2e1is", 0xa402},
    {"ipas2le1is", 0xa405}, {"ripas2le1is", 0xa406}, {"alle2os", 0x2408}, {"vae2os", 0xa409}, {"alle1os", 0x240c}, {"vale2os", 0xa40d},
    {"vmalls12e1os", 0x240e}, {"rvae2is", 0xa411}, {"rvale2is", 0xa415}, {"alle2is", 0x2418}, {"vae2is", 0xa419}, {"alle1is", 0x241c},
    {"vale2is", 0xa41d}, {"vmalls12e1is", 0x241e}, {"ipas2e1os", 0xa420}, {"ipas2e1", 0xa421}, {"ripas2e1", 0xa422}, {"ripas2e1os", 0xa423},
    {"ipas2le1os", 0xa424}, {"ipas2le1", 0xa425}, {"ripas2le1", 0xa426}, {"ripas2le1os", 0xa427}, {"rvae2os", 0xa429}, {"rvale2os", 0xa42d},
    {"rvae2", 0xa431}, {"rvale2", 0xa435}, {"alle2", 0x2438}, {"vae2", 0xa439}, {"alle1", 0x243c}, {"vale2", 0xa43d}, {"vmalls12e1", 0x243e},
    {"alle3os", 0x3408}, {"vae3os", 0xb409}, {"vale3os", 0xb40d}, {"rvae3is", 0xb411}, {"rvale3is", 0xb415}, {"alle3is", 0x3418}, {"vae3is", 0xb419},
    {"vale3is", 0xb41d}, {"rvae3os", 0xb429}, {"rvale3os", 0xb42d}, {"rvae3", 0xb431}, {"rvale3", 0xb435}, {"alle3", 0x3438}, {"vae3", 0xb439},
    {"vale3", 0xb43d},
};

} // namespace a64
} // namespace host_mini_asm
