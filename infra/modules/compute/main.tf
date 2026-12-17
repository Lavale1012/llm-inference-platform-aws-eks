module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.0"

  name               = var.cluster_name
  kubernetes_version = var.kubernetes_version


  addons = {
    coredns = {}
    eks-pod-identity-agent = {
      before_compute = true
    }
    kube-proxy = {}
    vpc-cni = {
      before_compute = true
    }
    # Persistent volumes for model weights / caches (PVCs bind via this driver).
    aws-ebs-csi-driver = {}
    # Feeds the ContainerInsights metric namespace the node CPU/memory alarms read.
    amazon-cloudwatch-observability = {}
  }

  # Optional
  endpoint_public_access = true

  # Cluster admins are listed explicitly (var.cluster_admin_principals) rather
  # than "whoever created the cluster": the module's creator entry and default
  # KMS key admins follow the current Terraform caller, so a CI apply would
  # otherwise swap your admin access for the CI role's.
  enable_cluster_creator_admin_permissions = false
  kms_key_administrators                   = values(var.cluster_admin_principals)

  access_entries = merge(
    { for name, arn in var.cluster_admin_principals : "admin_${name}" => {
      principal_arn = arn
      policy_associations = {
        cluster_admin = {
          policy_arn   = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = { type = "cluster" }
        }
      }
    } },
    # CI plan/deploy role: admin only inside the "llm" namespace (it just rolls
    # the inference Deployment), plus cluster-wide read so `terraform plan` can
    # refresh the Helm releases (stored as Secrets in kube-system etc.) and the
    # llm Namespace. No `ci_role_arn == "" ? {} : ...` toggle: the ARN is
    # unknown until the role is created, which would make the whole map (and
    # the module's for_each keys) unknown at plan time on a fresh build.
    {
      ci = {
        principal_arn = var.ci_role_arn
        policy_associations = {
          namespace_admin = {
            policy_arn = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSAdminPolicy"
            access_scope = {
              type       = "namespace"
              namespaces = ["llm"]
            }
          }
          cluster_view = {
            policy_arn   = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSAdminViewPolicy"
            access_scope = { type = "cluster" }
          }
        }
      }
    },
  )

  vpc_id                   = var.vpc_id
  subnet_ids               = var.subnet_ids
  control_plane_subnet_ids = var.control_plane_subnet_ids

  # EKS Managed Node Group(s)
  eks_managed_node_groups = {
    # General-purpose (CPU) nodes: run system pods, the LB controller,
    # CoreDNS, CSI/observability agents, etc.
    system = {
      # Starting on 1.30, AL2023 is the default AMI type for EKS managed node groups
      ami_type       = var.ami
      instance_types = var.instance_types

      min_size     = var.min_size
      max_size     = var.max_size
      desired_size = var.desired_size
    }

    # GPU nodes for LLM inference. Tainted so only GPU workloads (pods that
    # tolerate nvidia.com/gpu) schedule here, keeping expensive GPUs free of
    # system pods. Requires the NVIDIA device plugin DaemonSet in-cluster to
    # advertise the nvidia.com/gpu resource.
    gpu = {
      ami_type       = var.gpu_ami_type
      instance_types = var.gpu_instance_types

      min_size     = var.gpu_min_size
      max_size     = var.gpu_max_size
      desired_size = var.gpu_desired_size

      labels = {
        "workload-type" = "gpu-inference"
      }

      taints = {
        gpu = {
          key    = "nvidia.com/gpu"
          value  = "true"
          effect = "NO_SCHEDULE"
        }
      }
    }
  }

  tags = {
    Environment = "dev"
    Terraform   = "true"
  }
}

# IAM role for the AWS Load Balancer Controller, granted to its service
# account via EKS Pod Identity. The submodule attaches the maintained
# LB Controller IAM policy so we don't have to inline it.
module "aws_lb_controller_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 1.0"

  name = "${var.cluster_name}-aws-lbc"

  attach_aws_lb_controller_policy = true

  # Bind the role to the controller's service account in kube-system.
  associations = {
    this = {
      cluster_name    = module.eks.cluster_name
      namespace       = "kube-system"
      service_account = "aws-load-balancer-controller"
    }
  }

  tags = {
    Environment = "dev"
    Terraform   = "true"
  }
}

# Install the AWS Load Balancer Controller via Helm. It watches Ingress /
# Service resources and provisions ALBs/NLBs, registering pods as targets.
# Permissions come from the Pod Identity association above, so the chart
# creates a plain service account with no IAM annotation.
resource "helm_release" "aws_lb_controller" {
  name       = "aws-load-balancer-controller"
  repository = "https://aws.github.io/eks-charts"
  chart      = "aws-load-balancer-controller"
  namespace  = "kube-system"
  version    = var.aws_lb_controller_chart_version

  set = [
    {
      name  = "clusterName"
      value = module.eks.cluster_name
    },
    {
      name  = "serviceAccount.create"
      value = "true"
    },
    {
      name  = "serviceAccount.name"
      value = "aws-load-balancer-controller"
    },
    {
      name  = "region"
      value = var.aws_region
    },
    {
      name  = "vpcId"
      value = var.vpc_id
    },
  ]

  # The IAM role/association must exist before the controller starts, and the
  # cluster must be reachable (node group ready to schedule the pod).
  depends_on = [
    module.aws_lb_controller_pod_identity,
    module.eks,
  ]
}

# NVIDIA device plugin: a DaemonSet that advertises the nvidia.com/gpu resource
# so Kubernetes can schedule GPU workloads. Without it, GPU nodes exist but pods
# requesting nvidia.com/gpu stay Pending. It must tolerate the GPU taint and
# only run on GPU nodes (nodeSelector on the label set in the gpu node group).
resource "helm_release" "nvidia_device_plugin" {
  name             = "nvidia-device-plugin"
  repository       = "https://nvidia.github.io/k8s-device-plugin"
  chart            = "nvidia-device-plugin"
  namespace        = "nvidia-device-plugin"
  create_namespace = true
  version          = var.nvidia_device_plugin_chart_version

  set = [
    {
      name  = "tolerations[0].key"
      value = "nvidia.com/gpu"
    },
    {
      name  = "tolerations[0].operator"
      value = "Equal"
    },
    {
      name  = "tolerations[0].value"
      value = "true"
    },
    {
      name  = "tolerations[0].effect"
      value = "NoSchedule"
    },
    {
      name  = "nodeSelector.workload-type"
      value = "gpu-inference"
    },
  ]

  depends_on = [module.eks]
}

# Private ECR repository for application images. EKS nodes can pull from it
# automatically (the managed node group IAM role has
# AmazonEC2ContainerRegistryReadOnly). Push access is granted to the cluster
# admins (var.cluster_admin_principals) plus any CI role ARNs supplied via
# var.ecr_push_role_arns.
module "ecr" {
  source  = "terraform-aws-modules/ecr/aws"
  version = "~> 3.0"

  repository_name = "${var.repository_name}-ecr"

  # Image hardening: immutable tags prevent overwriting a pushed tag,
  # scan-on-push surfaces CVEs when an image is pushed.
  repository_image_tag_mutability = var.image_tag_mutability
  repository_image_scan_on_push   = var.image_scan_on_push

  repository_read_write_access_arns = concat(
    values(var.cluster_admin_principals),
    var.ecr_push_role_arns,
  )

  # Lifecycle rules are evaluated by ascending priority; each image is expired by
  # at most one rule. CI pushes "sha-<gitsha>" tags (see build-and-push.sh) and
  # releases use "v" tags — both prefixes need their own keep-rule, or one class
  # accumulates forever (each image is multi-GB: CUDA base + baked model).
  repository_lifecycle_policy = jsonencode({
    rules = [
      {
        rulePriority = 1,
        description  = "Keep last 30 release (v-prefixed) images",
        selection = {
          tagStatus     = "tagged",
          tagPrefixList = ["v"],
          countType     = "imageCountMoreThan",
          countNumber   = 30
        },
        action = {
          type = "expire"
        }
      },
      {
        rulePriority = 2,
        description  = "Keep last 20 CI (sha-prefixed) images",
        selection = {
          tagStatus     = "tagged",
          tagPrefixList = ["sha-"],
          countType     = "imageCountMoreThan",
          countNumber   = 20
        },
        action = {
          type = "expire"
        }
      },
      {
        rulePriority = 3,
        description  = "Expire untagged images after 3 days",
        selection = {
          tagStatus   = "untagged",
          countType   = "sinceImagePushed",
          countUnit   = "days",
          countNumber = 3
        },
        action = {
          type = "expire"
        }
      }
    ]
  })

  tags = {
    Terraform   = "true"
    Environment = "dev"
  }
}
