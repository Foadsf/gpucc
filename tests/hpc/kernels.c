// Runs every kernel of an OpenCL C file as the driver compiles it, and as gpucc has compiled it to SPIR-V: with OpenCL,
// Vulkan and OpenGL, on all devices that take SPIR-V. The results have to be the same.
// usage: kernels FILE.cl PREFIX    with the modules PREFIX.opencl.spv, PREFIX.vulkan.spv and PREFIX.opengl.spv; missing ones are left out
#define CL_TARGET_OPENCL_VERSION 210
#include <CL/cl.h>
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GL/glcorearb.h>
#include <math.h>
#include <string.h>
#include <vulkan/vulkan.h>
#include "check.h"

enum { BYTES = 16384, ARGS = 16, KERNELS = 512, LOCAL = 64 };
enum kind { BUFFER, GROUP, NUMBER };
struct arg { enum kind kind; char type[32]; int size; unsigned char value[16]; };
struct kernel {
    char name[64];
    int args, buffers;
    struct arg arg[ARGS];
    size_t global[3], local[3];
    unsigned char *result[ARGS];
};
static struct kernel kernels[KERNELS];
static int count, bad, ran;

static void *read_file(const char *prefix, const char *suffix, size_t *size) {
    char name[4096];
    snprintf(name, sizeof name, "%s%s", prefix, suffix);
    FILE *f = fopen(name, "rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    *size = (size_t)ftell(f);
    rewind(f);
    char *data = malloc(*size + 1);
    if (fread(data, 1, *size, f) != *size) exit(1);
    data[*size] = 0;
    fclose(f);
    return data;
}

static unsigned random_state;
static unsigned next_random(void) { random_state = random_state * 1103515245u + 12345u; return random_state >> 8 ^ random_state << 20; }

static int is_integer(const char *t) { return strstr(t, "char") || strstr(t, "short") || strstr(t, "int") || strstr(t, "long"); }

static void fill(void *data, const struct arg *a, int seed) {
    random_state = 77u + (unsigned)seed * 1000003u;
    if (strstr(a->type, "double")) for (int i = 0; i < BYTES / 8; i++) ((double *)data)[i] = ((int)(next_random() % 128) - 64) * 0.125;
    else if (!is_integer(a->type)) for (int i = 0; i < BYTES / 4; i++) ((float *)data)[i] = ((int)(next_random() % 128) - 64) * 0.125f;
    else for (int i = 0; i < BYTES / 4; i++) ((unsigned *)data)[i] = next_random() % 4 ? next_random() % 200 - 100 : next_random();
}

// Bytes of a type by its name, without vectors
static int lane_size(const char *t) { return strstr(t, "char") ? 1 : strstr(t, "short") ? 2 : strstr(t, "long") || strstr(t, "double") ? 8 : 4; }
static int type_size(const char *t) {
    int n = 0;
    for (; *t && (*t < '0' || *t > '9'); t++) n++;
    const int lanes = *t ? atoi(t) : 1;
    return lane_size(t - n) * (lanes == 3 ? 4 : lanes);
}

static int near(double a, double b, double tolerance) {
    if (a == b || (isnan(a) && isnan(b))) return 1;
    return fabs(a - b) <= tolerance * (fabs(a) + fabs(b) + 1);
}
static int compare(const char *with, const char *device, const struct kernel *k, int buffer, const char *type, const unsigned char *got, double tolerance) {
    const unsigned char *want = k->result[buffer];
    const int exact = is_integer(type), size = strstr(type, "double") ? 8 : exact ? lane_size(type) : 4, three = type[strlen(type) - 1] == '3';
    for (int i = 0; i < BYTES / size; i++) {
        double x = 0, y = 0;
        long long a = 0, b = 0;
        if (three && i % 4 == 3) continue;  // the fourth part of a vector of three has no value
        memcpy(&a, got + i * size, (size_t)size);
        memcpy(&b, want + i * size, (size_t)size);
        if (a == b) continue;
        if (size == 8) { x = ((const double *)got)[i]; y = ((const double *)want)[i]; }
        else if (!exact) { x = ((const float *)got)[i]; y = ((const float *)want)[i]; }
        if (!exact && near(x, y, tolerance)) continue;
        printf("%s on %s: kernel %s, buffer %d, at %d: %llx (%.9g) instead of %llx (%.9g)\n", with, device, k->name, buffer, i, a, x, b, y);
        bad++;
        return 1;
    }
    return 0;
}

// ---- OpenCL
static void describe(cl_kernel kernel, cl_device_id device, struct kernel *k) {
    cl_uint n;
    DO(clGetKernelInfo(kernel, CL_KERNEL_FUNCTION_NAME, sizeof k->name, k->name, NULL));
    DO(clGetKernelInfo(kernel, CL_KERNEL_NUM_ARGS, sizeof n, &n, NULL));
    if (n > ARGS) { puts("too many arguments"); exit(1); }
    k->args = (int)n;
    size_t reqd[3] = {0, 0, 0};
    DO(clGetKernelWorkGroupInfo(kernel, device, CL_KERNEL_COMPILE_WORK_GROUP_SIZE, sizeof reqd, reqd, NULL));
    for (int i = 0; i < 3; i++) { k->local[i] = reqd[0] ? reqd[i] : i ? 1 : 16; k->global[i] = k->local[i] * (k->local[i] > 1 ? 2 : 1); }
    if (!reqd[0]) k->global[0] = 64;
    for (cl_uint i = 0; i < n; i++) {
        struct arg *a = &k->arg[i];
        cl_kernel_arg_address_qualifier space;
        char name[64];
        DO(clGetKernelArgInfo(kernel, i, CL_KERNEL_ARG_ADDRESS_QUALIFIER, sizeof space, &space, NULL));
        DO(clGetKernelArgInfo(kernel, i, CL_KERNEL_ARG_TYPE_NAME, sizeof a->type, a->type, NULL));
        DO(clGetKernelArgInfo(kernel, i, CL_KERNEL_ARG_NAME, sizeof name, name, NULL));
        a->kind = space == CL_KERNEL_ARG_ADDRESS_LOCAL ? GROUP : space == CL_KERNEL_ARG_ADDRESS_PRIVATE ? NUMBER : BUFFER;
        for (char *c = a->type; *c; c++) if (*c == '*') *c = 0;
        if (a->kind == BUFFER) k->buffers++;
        if (a->kind == GROUP) a->size = LOCAL * type_size(a->type);
        if (a->kind != NUMBER) continue;
        a->size = type_size(a->type);
        for (int at = 0; at < a->size; at += lane_size(a->type)) {
            const int v = !strcmp(name, "mode") ? 1 : strstr(a->type, "uint") ? 32 : 10 + at;
            if (strstr(a->type, "float")) *(float *)(a->value + at) = 1.5f + (float)at;
            else if (strstr(a->type, "double")) *(double *)(a->value + at) = 1.5 + at;
            else memcpy(a->value + at, &(long long){v}, (size_t)lane_size(a->type));
        }
    }
}

static void run_opencl(cl_context context, cl_command_queue queue, cl_program program, struct kernel *k, const char *device) {
    cl_int e;
    cl_mem mem[ARGS];
    cl_kernel kernel = clCreateKernel(program, k->name, &e);
    if (e) { printf("OpenCL on %s: no kernel %s: %d\n", device, k->name, e); bad++; return; }
    int buffers = 0;
    unsigned char *data = malloc(BYTES);
    for (int i = 0; i < k->args; i++) {
        const struct arg *a = &k->arg[i];
        if (a->kind == BUFFER) {
            fill(data, a, i);
            mem[buffers] = clCreateBuffer(context, CL_MEM_READ_WRITE | CL_MEM_COPY_HOST_PTR, BYTES, data, &e);
            DO(e);
            DO(clSetKernelArg(kernel, (cl_uint)i, sizeof(cl_mem), &mem[buffers++]));
        } else DO(clSetKernelArg(kernel, (cl_uint)i, (size_t)a->size, a->kind == GROUP ? NULL : a->value));
    }
    e = clEnqueueNDRangeKernel(queue, kernel, 3, NULL, k->global, k->local, 0, NULL, NULL);
    if (!e) e = clFinish(queue);
    if (e) { printf("OpenCL on %s: kernel %s: %d\n", device, k->name, e); bad++; }
    for (int i = 0, b = 0; i < k->args; i++) {
        if (k->arg[i].kind != BUFFER) continue;
        DO(clEnqueueReadBuffer(queue, mem[b], CL_TRUE, 0, BYTES, data, 0, NULL, NULL));
        if (!k->result[b]) { k->result[b] = data; data = malloc(BYTES); }
        else if (!e && compare("OpenCL", device, k, b, k->arg[i].type, data, 1e-6)) e = 1;
        clReleaseMemObject(mem[b++]);
    }
    free(data);
    clReleaseKernel(kernel);
    ran++;
}

static cl_program build(cl_context context, cl_device_id device, const char *name, const void *text, size_t size, int source) {
    cl_int e;
    static char log[20000];
    cl_program p = source ? clCreateProgramWithSource(context, 1, (const char **)&text, &size, &e) : clCreateProgramWithIL(context, text, size, &e);
    if (!e) e = clBuildProgram(p, 1, &device, source ? "-cl-kernel-arg-info" : "", NULL, NULL);
    if (!e) return p;
    log[0] = 0;
    if (p) clGetProgramBuildInfo(p, device, CL_PROGRAM_BUILD_LOG, sizeof log, log, NULL);
    printf("OpenCL on %s: %s does not build: %d\n%.3000s\n", name, source ? "the source" : "the SPIR-V module", e, log);
    bad++;
    return NULL;
}

// `il_devices`: the devices that take SPIR-V; otherwise the others, whose results are good enough to compare Vulkan and OpenGL with
static int opencl(int il_devices, const char *source, size_t source_size, const void *module, size_t module_size) {
    cl_platform_id platforms[8];
    cl_uint n = 0;
    int devices = 0;
    if (clGetPlatformIDs(8, platforms, &n)) n = 0;
    for (cl_uint i = 0; i < n && i < 8; i++) {
        cl_device_id device;
        char name[200] = "", il[200] = "", types[2000] = "";
        cl_int e;
        cl_uint some = 0;
        if (clGetDeviceIDs(platforms[i], CL_DEVICE_TYPE_ALL, 1, &device, &some) || !some) continue;
        if (clGetDeviceInfo(device, CL_DEVICE_IL_VERSION, sizeof il, il, NULL)) il[0] = 0;
        if ((strstr(il, "SPIR-V") != NULL) != il_devices) continue;
        DO(clGetDeviceInfo(device, CL_DEVICE_NAME, sizeof name, name, NULL));
        DO(clGetDeviceInfo(device, CL_DEVICE_EXTENSIONS, sizeof types, types, NULL));
        if (strstr(source, "double") && !strstr(types, "cl_khr_fp64")) { printf("OpenCL on %s: no double, left out\n", name); continue; }
        cl_context context = clCreateContext(NULL, 1, &device, NULL, NULL, &e);
        DO(e);
        cl_command_queue queue = clCreateCommandQueueWithProperties(context, device, NULL, &e);
        DO(e);
        cl_program theirs = build(context, device, name, source, source_size, 1);
        if (!theirs) continue;
        cl_kernel all[KERNELS];
        cl_uint found = 0;
        DO(clCreateKernelsInProgram(theirs, KERNELS, all, &found));
        for (cl_uint k = 0; k < found; k++) {  // each device has its own results to compare with
            for (int b = 0; b < ARGS; b++) free(kernels[k].result[b]);
            memset(&kernels[k], 0, sizeof kernels[k]);
            describe(all[k], device, &kernels[k]);
            clReleaseKernel(all[k]);
        }
        count = (int)found;
        for (int k = 0; k < count; k++) run_opencl(context, queue, theirs, &kernels[k], name);
        const int before = bad;
        cl_program ours = module && il_devices ? build(context, device, name, module, module_size, 0) : NULL;
        if (ours) {
            for (int k = 0; k < count; k++) run_opencl(context, queue, ours, &kernels[k], name);
            clReleaseProgram(ours);
            printf("OpenCL on %s: %d kernels, %d wrong\n", name, count, bad - before);
        }
        devices++;
        if (!il_devices) printf("OpenCL on %s: compiled the source only\n", name);
        clReleaseProgram(theirs);
        clReleaseCommandQueue(queue);
        clReleaseContext(context);
        if (!il_devices) break;
    }
    return devices;
}

// ---- Vulkan and OpenGL: the numbers are one block
static uint32_t pack(const struct kernel *k, unsigned char *block) {
    uint32_t end = 0;
    for (int i = 0; i < k->args; i++) {
        const uint32_t size = (uint32_t)k->arg[i].size;
        if (k->arg[i].kind != NUMBER) continue;
        end = (end + size - 1) / size * size;
        memcpy(block + end, k->arg[i].value, size);
        end += size;
    }
    return end;
}
static int first_group_constant(const struct kernel *k) {  // counts through the file, in the order of the module
    int n = 3;
    for (const struct kernel *p = kernels; p != k; p++) for (int i = 0; i < p->args; i++) n += p->arg[i].kind == GROUP;
    return n;
}
static int has_kernel(const uint32_t *module, size_t size, const char *name) {
    for (size_t at = 5; at < size / 4; at += module[at] >> 16) if ((module[at] & 0xFFFF) == 15 && !strcmp((const char *)&module[at + 3], name)) return 1;
    return 0;
}
static int needs(const uint32_t *module, size_t size, uint32_t capability) {
    for (size_t at = 5; at < size / 4 && (module[at] & 0xFFFF) == 17; at += module[at] >> 16) if (module[at + 1] == capability) return 1;
    return 0;
}

struct memory { VkBuffer handle; VkDeviceMemory memory; void *data; };

static struct memory make_buffer(VkPhysicalDevice physical, VkDevice device) {
    struct memory b;
    VkMemoryRequirements need;
    VkPhysicalDeviceMemoryProperties types;
    const VkMemoryPropertyFlags want = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
    uint32_t type = 0;
    vkGetPhysicalDeviceMemoryProperties(physical, &types);
    DO(vkCreateBuffer(device, &(VkBufferCreateInfo){.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .size = BYTES, .usage = VK_BUFFER_USAGE_STORAGE_BUFFER_BIT}, NULL, &b.handle));
    vkGetBufferMemoryRequirements(device, b.handle, &need);
    while (!(need.memoryTypeBits >> type & 1) || (types.memoryTypes[type].propertyFlags & want) != want) type++;
    DO(vkAllocateMemory(device, &(VkMemoryAllocateInfo){.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = need.size, .memoryTypeIndex = type}, NULL, &b.memory));
    DO(vkBindBufferMemory(device, b.handle, b.memory, 0));
    DO(vkMapMemory(device, b.memory, 0, BYTES, 0, &b.data));
    return b;
}

static void run_vulkan(VkPhysicalDevice physical, VkDevice device, uint32_t family, VkShaderModule module, const struct kernel *k, const char *name) {
    VkQueue queue;
    VkDescriptorSetLayout set_layout;
    VkPipelineLayout layout;
    VkPipeline pipeline;
    VkDescriptorPool pool;
    VkDescriptorSet set;
    VkCommandPool commands;
    VkCommandBuffer command;
    VkFence fence;
    struct memory mem[ARGS];
    VkDescriptorSetLayoutBinding bindings[ARGS];
    unsigned char block[256];
    const uint32_t numbers = pack(k, block);
    vkGetDeviceQueue(device, family, 0, &queue);
    for (int i = 0, b = 0; i < k->args; i++) {
        if (k->arg[i].kind != BUFFER) continue;
        mem[b] = make_buffer(physical, device);
        fill(mem[b].data, &k->arg[i], i);
        bindings[b] = (VkDescriptorSetLayoutBinding){.binding = (uint32_t)b, .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, .descriptorCount = 1, .stageFlags = VK_SHADER_STAGE_COMPUTE_BIT};
        b++;
    }
    DO(vkCreateDescriptorSetLayout(device, &(VkDescriptorSetLayoutCreateInfo){.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO, .bindingCount = (uint32_t)k->buffers, .pBindings = bindings}, NULL, &set_layout));
    DO(vkCreatePipelineLayout(device, &(VkPipelineLayoutCreateInfo){.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO, .setLayoutCount = 1, .pSetLayouts = &set_layout,
        .pushConstantRangeCount = numbers ? 1 : 0, .pPushConstantRanges = &(VkPushConstantRange){VK_SHADER_STAGE_COMPUTE_BIT, 0, (numbers + 3) / 4 * 4}}, NULL, &layout));
    uint32_t constant[3 + ARGS];
    VkSpecializationMapEntry entry[3 + ARGS];
    uint32_t constants = 0;
    for (; constants < 3; constants++) { constant[constants] = (uint32_t)k->local[constants]; entry[constants] = (VkSpecializationMapEntry){constants, constants * 4, 4}; }
    for (int i = 0, id = first_group_constant(k); i < k->args; i++) if (k->arg[i].kind == GROUP) {
        constant[constants] = LOCAL; entry[constants] = (VkSpecializationMapEntry){(uint32_t)id++, constants * 4, 4}; constants++;
    }
    const VkResult made = vkCreateComputePipelines(device, VK_NULL_HANDLE, 1, &(VkComputePipelineCreateInfo){.sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO, .layout = layout,
        .stage = {.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = VK_SHADER_STAGE_COMPUTE_BIT, .module = module, .pName = k->name,
                  .pSpecializationInfo = &(VkSpecializationInfo){constants, entry, constants * 4, constant}}}, NULL, &pipeline);
    if (made) { printf("Vulkan on %s: no pipeline for kernel %s: %d\n", name, k->name, made); bad++; return; }
    DO(vkCreateDescriptorPool(device, &(VkDescriptorPoolCreateInfo){.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO, .maxSets = 1, .poolSizeCount = 1,
        .pPoolSizes = &(VkDescriptorPoolSize){VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, ARGS}}, NULL, &pool));
    DO(vkAllocateDescriptorSets(device, &(VkDescriptorSetAllocateInfo){.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO, .descriptorPool = pool, .descriptorSetCount = 1, .pSetLayouts = &set_layout}, &set));
    for (int b = 0; b < k->buffers; b++)
        vkUpdateDescriptorSets(device, 1, &(VkWriteDescriptorSet){.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, .dstSet = set, .dstBinding = (uint32_t)b, .descriptorCount = 1,
            .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, .pBufferInfo = &(VkDescriptorBufferInfo){mem[b].handle, 0, VK_WHOLE_SIZE}}, 0, NULL);
    DO(vkCreateCommandPool(device, &(VkCommandPoolCreateInfo){.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, .queueFamilyIndex = family}, NULL, &commands));
    DO(vkAllocateCommandBuffers(device, &(VkCommandBufferAllocateInfo){.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, .commandPool = commands, .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY, .commandBufferCount = 1}, &command));
    DO(vkBeginCommandBuffer(command, &(VkCommandBufferBeginInfo){.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO, .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT}));
    vkCmdBindPipeline(command, VK_PIPELINE_BIND_POINT_COMPUTE, pipeline);
    vkCmdBindDescriptorSets(command, VK_PIPELINE_BIND_POINT_COMPUTE, layout, 0, 1, &set, 0, NULL);
    if (numbers) vkCmdPushConstants(command, layout, VK_SHADER_STAGE_COMPUTE_BIT, 0, (numbers + 3) / 4 * 4, block);
    vkCmdDispatch(command, (uint32_t)(k->global[0] / k->local[0]), (uint32_t)(k->global[1] / k->local[1]), (uint32_t)(k->global[2] / k->local[2]));
    vkCmdPipelineBarrier(command, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, VK_PIPELINE_STAGE_HOST_BIT, 0, 1,
        &(VkMemoryBarrier){.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER, .srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT, .dstAccessMask = VK_ACCESS_HOST_READ_BIT}, 0, NULL, 0, NULL);
    DO(vkEndCommandBuffer(command));
    DO(vkCreateFence(device, &(VkFenceCreateInfo){.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO}, NULL, &fence));
    DO(vkQueueSubmit(queue, 1, &(VkSubmitInfo){.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1, .pCommandBuffers = &command}, fence));
    DO(vkWaitForFences(device, 1, &fence, VK_TRUE, 20000000000ull));
    int wrong = 0;
    for (int i = 0, b = 0; i < k->args; i++) {
        if (k->arg[i].kind != BUFFER) continue;
        if (!wrong) wrong = compare("Vulkan", name, k, b, k->arg[i].type, mem[b].data, 1e-3);
        vkDestroyBuffer(device, mem[b].handle, NULL);
        vkFreeMemory(device, mem[b++].memory, NULL);
    }
    ran++;
    vkDestroyFence(device, fence, NULL);
    vkDestroyCommandPool(device, commands, NULL);
    vkDestroyDescriptorPool(device, pool, NULL);
    vkDestroyPipeline(device, pipeline, NULL);
    vkDestroyPipelineLayout(device, layout, NULL);
    vkDestroyDescriptorSetLayout(device, set_layout, NULL);
}

static int vulkan(const uint32_t *code, size_t size) {
    VkInstance instance;
    VkPhysicalDevice all[8];
    uint32_t n = 8;
    int devices = 0;
    const VkApplicationInfo app = {.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO, .pApplicationName = "gpucc test", .apiVersion = VK_API_VERSION_1_2};
    if (vkCreateInstance(&(VkInstanceCreateInfo){.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &app}, NULL, &instance)) return 0;
    if (vkEnumeratePhysicalDevices(instance, &n, all) < 0) n = 0;
    for (uint32_t d = 0; d < n; d++) {
        VkPhysicalDeviceProperties about;
        VkQueueFamilyProperties families[16];
        VkDevice device;
        VkShaderModule module;
        uint32_t queues = 16, family = 0;
        const float priority = 1;
        vkGetPhysicalDeviceProperties(all[d], &about);
        if (about.apiVersion < VK_API_VERSION_1_2) continue;
        vkGetPhysicalDeviceQueueFamilyProperties(all[d], &queues, families);
        while (family < queues && !(families[family].queueFlags & VK_QUEUE_COMPUTE_BIT)) family++;
        if (family == queues) continue;
        VkPhysicalDeviceVulkan12Features f12 = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES};
        VkPhysicalDeviceVulkan11Features f11 = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES, .pNext = &f12};
        VkPhysicalDeviceFeatures2 f = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, .pNext = &f11};
        vkGetPhysicalDeviceFeatures2(all[d], &f);
        const struct { uint32_t capability; VkBool32 there; const char *what; } wants[] = {
            {11, f.features.shaderInt64, "long"}, {10, f.features.shaderFloat64, "double"}, {22, f.features.shaderInt16, "short"}, {39, f12.shaderInt8, "char"},
            {4433, f11.storageBuffer16BitAccess, "short in buffers"}, {4448, f12.storageBuffer8BitAccess, "char in buffers"},
            {4435, f11.storagePushConstant16, "short as argument"}, {4450, f12.storagePushConstant8, "char as argument"}};
        const char *lacks = NULL;
        for (size_t i = 0; i < sizeof wants / sizeof *wants; i++) if (!wants[i].there && needs(code, size, wants[i].capability)) lacks = wants[i].what;
        if (lacks) { printf("Vulkan on %s: no %s, left out\n", about.deviceName, lacks); continue; }
        DO(vkCreateDevice(all[d], &(VkDeviceCreateInfo){.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, .pNext = &f, .queueCreateInfoCount = 1,
            .pQueueCreateInfos = &(VkDeviceQueueCreateInfo){.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, .queueFamilyIndex = family, .queueCount = 1, .pQueuePriorities = &priority}}, NULL, &device));
        DO(vkCreateShaderModule(device, &(VkShaderModuleCreateInfo){.sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO, .codeSize = size, .pCode = code}, NULL, &module));
        const int before = bad;
        int done = 0;
        for (int k = 0; k < count; k++) if (has_kernel(code, size, kernels[k].name)) { run_vulkan(all[d], device, family, module, &kernels[k], about.deviceName); done++; }
        printf("Vulkan on %s: %d kernels, %d wrong\n", about.deviceName, done, bad - before);
        vkDestroyShaderModule(device, module, NULL);
        vkDestroyDevice(device, NULL);
        devices++;
    }
    vkDestroyInstance(instance, NULL);
    return devices;
}

#define FUNCTIONS(F) F(PFNGLGETSTRINGPROC, glGetString) F(PFNGLCREATESHADERPROC, glCreateShader) F(PFNGLSHADERBINARYPROC, glShaderBinary) \
    F(PFNGLSPECIALIZESHADERPROC, glSpecializeShader) F(PFNGLGETSHADERIVPROC, glGetShaderiv) F(PFNGLGETSHADERINFOLOGPROC, glGetShaderInfoLog) \
    F(PFNGLCREATEPROGRAMPROC, glCreateProgram) F(PFNGLATTACHSHADERPROC, glAttachShader) F(PFNGLLINKPROGRAMPROC, glLinkProgram) \
    F(PFNGLGETPROGRAMIVPROC, glGetProgramiv) F(PFNGLGETPROGRAMINFOLOGPROC, glGetProgramInfoLog) F(PFNGLUSEPROGRAMPROC, glUseProgram) F(PFNGLGENBUFFERSPROC, glGenBuffers) \
    F(PFNGLBINDBUFFERBASEPROC, glBindBufferBase) F(PFNGLBUFFERDATAPROC, glBufferData) F(PFNGLDISPATCHCOMPUTEPROC, glDispatchCompute) \
    F(PFNGLMEMORYBARRIERPROC, glMemoryBarrier) F(PFNGLGETBUFFERSUBDATAPROC, glGetBufferSubData) F(PFNGLDELETEBUFFERSPROC, glDeleteBuffers) F(PFNGLGETERRORPROC, glGetError)
#define DECLARE(type, name) static type name;
#define LOAD(type, name) if (!(name = (type)eglGetProcAddress(#name))) { puts("OpenGL: no " #name); return 0; }
FUNCTIONS(DECLARE)

static void run_opengl(const void *code, size_t size, const struct kernel *k, const char *name) {
    GLuint shader = glCreateShader(GL_COMPUTE_SHADER), program = glCreateProgram(), mem[ARGS + 1], index[3 + ARGS], constant[3 + ARGS], constants = 0;
    GLint ok = 0;
    unsigned char block[256];
    static unsigned char data[BYTES];
    glShaderBinary(1, &shader, GL_SHADER_BINARY_FORMAT_SPIR_V, code, (GLsizei)size);
    if (k->local[0] != 0 && needs(code, size, 1)) for (; constants < 3; constants++) { index[constants] = constants; constant[constants] = (GLuint)k->local[constants]; }
    for (int i = 0, id = first_group_constant(k); i < k->args; i++) if (k->arg[i].kind == GROUP) { index[constants] = (GLuint)id++; constant[constants++] = LOCAL; }
    glSpecializeShader(shader, k->name, constants, index, constant);
    if (glGetError()) glSpecializeShader(shader, k->name, constants - 3, index + 3, constant + 3);  // the kernels say their group size
    glGetShaderiv(shader, GL_COMPILE_STATUS, &ok);
    glAttachShader(program, shader);
    if (ok) { glLinkProgram(program); glGetProgramiv(program, GL_LINK_STATUS, &ok); }
    if (!ok) { char log[2000] = ""; glGetShaderInfoLog(shader, sizeof log, NULL, log); if (!log[0]) glGetProgramInfoLog(program, sizeof log, NULL, log); printf("OpenGL on %s: kernel %s: %s\n", name, k->name, log); bad++; return; }
    glGenBuffers(k->buffers + 1, mem);
    for (int i = 0, b = 0; i < k->args; i++) {
        if (k->arg[i].kind != BUFFER) continue;
        fill(data, &k->arg[i], i);
        glBindBufferBase(GL_SHADER_STORAGE_BUFFER, (GLuint)b, mem[b]);
        glBufferData(GL_SHADER_STORAGE_BUFFER, BYTES, data, GL_DYNAMIC_READ);
        b++;
    }
    const uint32_t numbers = pack(k, block);
    if (numbers) { glBindBufferBase(GL_SHADER_STORAGE_BUFFER, (GLuint)k->buffers, mem[k->buffers]); glBufferData(GL_SHADER_STORAGE_BUFFER, sizeof block, block, GL_STATIC_DRAW); }
    glUseProgram(program);
    glDispatchCompute((GLuint)(k->global[0] / k->local[0]), (GLuint)(k->global[1] / k->local[1]), (GLuint)(k->global[2] / k->local[2]));
    glMemoryBarrier(GL_BUFFER_UPDATE_BARRIER_BIT);
    int wrong = 0;
    for (int i = 0, b = 0; i < k->args; i++) {
        if (k->arg[i].kind != BUFFER) continue;
        glBindBufferBase(GL_SHADER_STORAGE_BUFFER, (GLuint)b, mem[b]);
        glGetBufferSubData(GL_SHADER_STORAGE_BUFFER, 0, BYTES, data);
        if (!wrong) wrong = compare("OpenGL", name, k, b, k->arg[i].type, data, 1e-3);
        b++;
    }
    glDeleteBuffers(k->buffers + 1, mem);
    DO(glGetError());
    ran++;
}

static int opengl(const void *code, size_t size) {
    EGLDisplay display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    EGLint major, minor, configs = 0;
    EGLConfig config;
    if (!eglInitialize(display, &major, &minor) || !eglBindAPI(EGL_OPENGL_API)) return 0;
    static const EGLint want[] = {EGL_RENDERABLE_TYPE, EGL_OPENGL_BIT, EGL_SURFACE_TYPE, 0, EGL_NONE};
    static const EGLint version[] = {EGL_CONTEXT_MAJOR_VERSION, 4, EGL_CONTEXT_MINOR_VERSION, 3, EGL_CONTEXT_OPENGL_PROFILE_MASK, EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT, EGL_NONE};
    eglChooseConfig(display, want, &config, 1, &configs);
    EGLContext context = eglCreateContext(display, configs ? config : EGL_NO_CONFIG_KHR, EGL_NO_CONTEXT, version);
    if (context == EGL_NO_CONTEXT || !eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, context)) return 0;
    FUNCTIONS(LOAD)
    const char *name = (const char *)glGetString(GL_RENDERER);
    if (needs(code, size, 22) || needs(code, size, 39)) { printf("OpenGL on %s: no char or short, left out\n", name); return 0; }
    const int before = bad;
    int done = 0;
    for (int k = 0; k < count; k++) if (has_kernel(code, size, kernels[k].name)) { run_opengl(code, size, &kernels[k], name); done++; }
    printf("OpenGL on %s: %d kernels, %d wrong\n", name, done, bad - before);
    eglTerminate(display);
    return 1;
}

int main(int argc, char **argv) {
    size_t source_size = 0, size = 0;
    if (argc != 3) { puts("usage: kernels FILE.cl PREFIX"); return 1; }
    setvbuf(stdout, NULL, _IOLBF, 0);
    char *source = read_file(argv[1], "", &source_size);
    void *module = read_file(argv[2], ".opencl.spv", &size);
    if (!source) { puts("no such file"); return 1; }
    if (!opencl(1, source, source_size, module, size)) {
        puts("OpenCL: no device that takes this as SPIR-V");
        if (!opencl(0, source, source_size, module, size)) return NO_DEVICE;
    }
    if ((module = read_file(argv[2], ".vulkan.spv", &size)) && !vulkan(module, size)) puts("Vulkan: no device for this");
    if ((module = read_file(argv[2], ".opengl.spv", &size)) && !opengl(module, size)) puts("OpenGL: no device for this");
    printf("%d runs, %d wrong\n", ran, bad);
    return bad != 0;
}
